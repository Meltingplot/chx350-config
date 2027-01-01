; THIS FILE CONTAINS CE RELEVANT CONFIGURATIONS, ANY CHANGES TO THIS FILE MAY RESULT IN A LOST OF THE CE DECLARATION
; Bed mains relay (L+N, out8 = P3) follows the doors - expression trigger T11
; (ce-declaration/ce-declaration.g, M581.1). RRF fires it when the relay's state does not match
; the doors: on although a door is open, or off although both are closed.
; Door open: bed SSR off, wait, relay off - the relay opens without load.
; Doors closed: relay on, in every operating mode (the weekly self-test heats in default mode).
; operating-mode/automatic.g switches it on as well, before trigger3.g restores the heaters.
; It follows the doors, not the mode: after a job the machine is in default mode already, and
; trigger4.g then does nothing when a door opens.
; The loop ends once relay and doors agree. A trigger whose expression stays true never fires
; again, so this macro must not leave a mismatch behind when a door moved while it ran.

if global.debug
  echo "trigger11 executed"

var start = 0
while iterations < 5 && state.gpOut[3].pwm != min(sensors.gpIn[2].value, sensors.gpIn[3].value)
  if sensors.gpIn[2].value == 1 && sensors.gpIn[3].value == 1
    ; confirm before closing (globals, "CONFIRMING"); on disagreement the loop decides again
    if sensors.gpIn[2].value == 1 && sensors.gpIn[3].value == 1
      M42 P3 S{1}                       ; {} keeps M42 and M140 out of the queue, where they would wait for moves
  else
    ; trigger4.g has the lower number and ran first. Still automatic mode means that it read the
    ; door as closed again: run it once more, it saves the heater states and halts on motion.
    if ("" ^ global.machine_mode) != "default"
      M98 P"0:/sys/trigger4.g"
    if sensors.gpIn[2].value != 1 || sensors.gpIn[3].value != 1
      ; a bed heating in default mode: trigger3.g brings it back with automatic mode
      if heat.heaters[0].state == "active" || heat.heaters[0].state == "standby"
        set global.saved_bed_heater_state = heat.heaters[0].state
      M140 P0 S{-273.15}                ; SSR off
      ; With slow switching (M950 W, config.g) the SSR's input goes off at once. On firmware without
      ; it, it can stay on for one PWM period (56 ms, out7 runs at 17.9 Hz). The SSR itself conducts
      ; on for up to half a mains cycle (10 ms): 150 ms covers both. Never G4 here,
      ; it waits for the end of all motion and would hold the emergency stop's trigger2.g.
      ; msUpTime (0..999) is one lookup, upTime + msUpTime would be two and can tear.
      set var.start = state.msUpTime
      while mod(state.msUpTime - var.start + 1000, 1000) < 150 && iterations < 2000
        if global.debug && iterations == 0
          echo "trigger11: bed SSR off, waiting for the relay"
      M42 P3 S{0}                       ; relay off

if state.gpOut[3].pwm != min(sensors.gpIn[2].value, sensors.gpIn[3].value)
  M118 P0 L1 S"Warning: bed mains relay does not match the doors - open and close a door"
