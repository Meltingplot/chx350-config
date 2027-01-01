; THIS FILE CONTAINS CE RELEVANT CONFIGURATIONS, ANY CHANGES TO THIS FILE MAY RESULT IN A LOST OF THE CE DECLARATION
; Bed switched on while its mains relay is off - expression trigger T12
; (ce-declaration/ce-declaration.g, M581.1). With a door open the relay is off (trigger11.g) and
; the bed cannot heat: RRF would report a heater fault ("temperature rising too slowly") for a
; state that is intended. So the bed goes off again at once, with a warning.
; Each attempt fires again: switching the bed off makes the expression false.

if global.debug
  echo "trigger12 executed"

; re-check: the doors may have closed since (trigger11.g switched the relay on)
if state.gpOut[3].pwm == 0 && heat.heaters[0].state != "off" && heat.heaters[0].state != "fault"
  ; A job's bed comes back with automatic mode (trigger3.g). Switched on by hand it stays off:
  ; closing the doors must not start a heater nobody expects.
  if job.file.fileName != null && (heat.heaters[0].state == "active" || heat.heaters[0].state == "standby")
    set global.saved_bed_heater_state = heat.heaters[0].state
    M140 P0 S{-273.15}                  ; {} keeps it out of the queue, where it would wait for moves
    M118 P0 L1 S"Warning: a door is open - bed heater switched off, it heats again once both doors are closed"
  else
    M140 P0 S{-273.15}
    M118 P0 L1 S"Warning: a door is open - bed heater switched off. Close both doors, then switch it on again"
