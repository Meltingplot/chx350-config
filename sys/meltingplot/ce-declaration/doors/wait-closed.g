; ce-declaration/doors/wait-closed.g - wait until both doors are closed.
; ce-declaration/doors/ensure-checked-closed.g has the same wait written out (one macro level
; less on the homing and filament paths): keep the two in step.
set global.result = 0
while (sensors.gpIn[2].value == 0 || sensors.gpIn[3].value == 0)
    M291 P"Please close both doors and press ok!" S2