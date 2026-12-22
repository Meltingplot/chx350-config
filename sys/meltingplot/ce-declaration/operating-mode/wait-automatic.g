; ce-declaration/operating-mode/wait-automatic.g
; Waits until the machine is in automatic mode: both door switches verified and both doors
; closed (ensure_safety, which prompts the operator), then up to 5 s for daemon.g to run the
; upgrade (operating-mode/automatic.g). For a macro that moves or heats after a long wait or
; a prompt: a door opened meanwhile dropped the machine to default mode, and ensure_safety
; alone returns as soon as the doors read closed, while automatic.g is still running.
;   M98 P"0:/sys/meltingplot/ce-declaration/operating-mode/wait-automatic.g"
; Hands back 0 in global.result once automatic mode is reached, 1 when it is not -
; valid on the caller's very next line only.

if global.debug
  echo "ce-declaration/operating-mode/wait-automatic.g"

M98 P"0:/sys/meltingplot/ensure_safety"
set global.result = 1                 ; after the door check - ensure_safety resets global.result to 0

while global.machine_mode != "automatic" && iterations < 10
  G4 P500                             ; daemon.g upgrades within one cycle of the doors closing
if global.machine_mode != "automatic"
  M118 P0 S"Warning: automatic mode not reached after the doors were closed"
  M99

M400                                  ; dsf specific
G4 P500                               ; dsf specific - wait for the keepout zone to be removed, as print_start
set global.result = 0
