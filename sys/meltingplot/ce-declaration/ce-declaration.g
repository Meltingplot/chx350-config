; THIS FILE CONTAINS CE RELEVANT CONFIGURATIONS, ANY CHANGES TO THIS FILE MAY RESULT IN A LOST OF THE CE DECLARATION

M576 S25 F5 P4 B50 D0                                   ; disable SPI slowdown

M950 J2 C"^io7.in"                                      ; create doorswitch left
M950 J3 C"^io8.in"                                      ; create doorswitch right
M950 J4 C"^io6.in"                                      ; create doorswitch hatch (not fitted yet, not part of the door checks)
; T3 heater restore (trigger3.g) once automatic mode is reached after the doors closed: fires
; when the hardened mirror machine_mode_safe turns to the automatic pattern (globals). An
; expression trigger, not the door-closed edge - the switch to automatic mode comes later, from
; daemon.g, and trigger3.g no longer waits for it. Numeric compare, no string literal.
M581.1 T3 P"global.machine_mode_safe == 1431655765" R0
M581 T4 P2:3 S0 R0                                      ; configure E1 as door switch (door opened)

M950 P3 C"out8"                                         ; Configure P3 as output for 230V Relais

;M913 X1 Y1 Z1 U1                                        ; reduce motor currents to 1%
;M913 X100 Y100 Z100 U100                                ; revert motor currents to 100%
; The bed's mains relay (L+N) follows the doors: on only while both are closed (gpIn 1 = closed).
; T11 (trigger11.g) fires when relay and doors disagree and switches it, on opening only after the
; bed's SSR is off. Set here first: T11 takes the expression's value now as its initial state and
; fires on a change only.
M42 P3 S{min(sensors.gpIn[2].value, sensors.gpIn[3].value)} ; 230V Relais
M581.1 T11 P"state.gpOut[3].pwm != min(sensors.gpIn[2].value, sensors.gpIn[3].value)" R0
; T12 (trigger12.g): bed switched on while the relay is off (door open) - off again with a warning,
; before RRF reports a heater fault. The state is told by its length, because a string literal in
; an expression is garbage on every main-loop pass (config.g): off 3, fault 5, active and tuning 6,
; standby 7. The brackets are needed: # directly on an object model path counts arrays only.
M581.1 T12 P"state.gpOut[3].pwm == 0 && #(heat.heaters[0].state) > 5" R0

;M582 T4                                                 ; check door switch

M98 P"0:/sys/meltingplot/ce-declaration/reload-operating-mode.g"