; heatup_and_home.g - heats bed and tool, waits for the heat soak and homes. Default mode
; switches the heaters off and limits them to 50 C, so M116 would wait forever there.

if job.file.fileName != null
  echo "Error: a print job is running - abort!"
  M99

if global.machine_mode != "automatic"
  echo "Error: machine not in automatic mode - abort!"
  M99

var bed_temp = 90.0 ; Bed temperature in °C
var tool_temp = 180.0 ; Tool temperature in °C

var wait_for_heatsoak = true

var bed_heater = heat.bedHeaters[0]
var tool_heater = tools[0].heaters[0]

if heat.heaters[var.bed_heater].active != 0
  set var.bed_temp = heat.heaters[var.bed_heater].active

if heat.heaters[var.tool_heater].active != 0
  set var.tool_temp = heat.heaters[var.tool_heater].active

if heat.heaters[var.bed_heater].current > (var.bed_temp - 10) && heat.heaters[var.tool_heater].current > (var.tool_temp - 50)
  set var.wait_for_heatsoak = false

M140 H0 S{var.bed_temp} R{var.bed_temp-20} ; set bed temperature to 90°C and ramp rate to 60°C
M568 P0 S{var.tool_temp} R{var.tool_temp-100} A2; set hotend temperature to 180°C and ramp rate to 80°C

M291 P"Waiting for Heaters. This Message may disappear but the macro is still executed! Be patient." ; display message to user
M116 ; wait for all heaters to reach their target temperatures

if var.wait_for_heatsoak
  M291 P"Waiting for heat soak. This takes 5 minutes." S1 ; notify user about heat soak
  G4 S{5 * 60} ; wait for 5 minutes to allow heat soak

; A door may have opened during the minutes above, which dropped the machine to default mode.
; wait-automatic.g, not G28's door check alone: that one returns as soon as the doors read
; closed, while daemon.g is still running automatic.g. On failure the heaters this macro
; switched on go off, and trigger3.g must not bring them back.
M98 P"0:/sys/meltingplot/ce-declaration/operating-mode/wait-automatic.g"
if global.result != 0
  set global.saved_bed_heater_state = "off"
  set global.saved_tool_heater_states[0] = "off"
  M140 P0 S-273.15
  M568 P0 A0
  echo "Error: automatic mode not reached - heaters off, homing aborted"
  M99

G28
M291 P"Heatup and homing completed. The printer is now ready for the next steps." S2 ; notify user
