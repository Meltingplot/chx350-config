M566 X720.0 Y720.0 Z72.00 U720.0 E1800.00 P1            ; set maximum instantaneous speed changes (mm/min) and apply jerk on every move
M203 X50000.00 Y60000.00 Z1800.00 U60000 E2400.00       ; set maximum speeds (mm/min)
M201 X6000.00 Y6000.00 Z400.00 U6000 E3000.00           ; set accelerations (mm/s^2)
M201.1 X500 Y500 U500 Z100 E1000                        ; set homing accelerations (mm/s^2)
M204 P4000 T6000                                        ; Set printing and travel accelerations
M906 X2500 Y2500 Z1500 U2500 E1400                      ; set motor currents (mA) and motor idle factor in per cent
M906 I30 S30                                            ; Set idle timeout

M917 X70 Y70 U70                                        ; set reduced current for X, Y and U
M917 Z70                                                ; set reduced current for Z
M917 E70                                                ; set reduced current for E

M915 Z S15 F1 R0                                        ; stall detection for high current

M599 Z-1:-1 S0                                          ; clear keepout zone
M400 ; dsf specific
M302 P0 S160 R90                                        ; allow extrusion again

; Give every heater back the limit default.g found before it capped it at 50 C (globals,
; heater_max_saved): config.g's limit or the filament's own from its config-override.g (e.g.
; 350 C). Only a heater still at that cap: this file also runs in automatic mode
; (reload-operating-mode.g after align-motors.g, at every Z homing), where the limit is right
; already. A saved value that cannot be one (0 = nothing saved, or a corrupted global) gives
; config.g's limit, as this file set before. No M703 for the filament's cap any more: it ran
; the profile's config.g, and with a load pending the load, inside homez.g - RRF's 10 macro
; frames overflowed (2026-12-02, tools/macro_depth.py).
if heat.heaters[0].max <= 50
  M143 H0 S{(global.heater_max_saved[0] > 50 && global.heater_max_saved[0] <= 120) ? global.heater_max_saved[0] : 120} A0
if heat.heaters[1].max <= 50
  M143 H1 S{(global.heater_max_saved[1] > 50 && global.heater_max_saved[1] <= 450) ? global.heater_max_saved[1] : 300} A0

set global.machine_mode = "automatic"
; the hardened mirror last (globals, machine_mode_safe): trigger T3 restores the heaters when
; it turns, so everything above has to be done by then
set global.machine_mode_safe = 0x55555555
echo "Automatic Mode"