; filament-profile/calibration-key.g
; Builds the key every filament-profile file that depends on the installed hardware is
; named after: "<filament diameter>-<nozzle diameter>", both with two decimals of fixed
; width, e.g. "2.85-0.40" or "1.75-0.60" (filament first, so a directory listing groups
; the 2.85 and the 1.75 files). Used by config-auto-esteps-<key>.g, config-auto-nle-<key>.g,
; config-auto-pa-<key>.g and nozzle-<key>.g: e-steps, NLE, PA, retraction and heater
; feedforward all depend on the filament diameter as much as on the nozzle - a 1.75 mm
; extruder has different gears, and at the same filament speed 2.85 mm moves 2.65 times
; the volume - so a result only ever describes the pair it was measured with.
;   M98 P"0:/sys/meltingplot/filament-profile/calibration-key.g" T0
; T<tool> is optional and defaults to the current tool. The key is handed back in
; global.result (RRF macros cannot return a value) - read it on the next line.
; Writers (the three calibration macros, filament-profile/create-nozzle-file.g) build file names from
; this key; readers go through filament-profile/find-calibration-file.g, which adds the fallback chain
; for files predating the filament suffix (and duplicates this format for it).
; Never concatenate the raw floats instead: RRF keeps the decimal places a value was
; written with (0.4 -> "0.4", 0.4000 -> "0.4000", computed -> "0.4000000"), see globals.

if global.debug
  echo "filament-profile/calibration-key.g"

var tool = exists(param.T) ? ((param.T == 1) ? 1 : 0) : min(max(state.currentTool, 0), 1)

; the two halves of the key, formatted as lib/format-number.g does with D2 W0 ("2.85",
; "0.40") and written out here: on the filament load path this file runs at macro level 9,
; and the call to format-number.g would be one level more (2026-12-02, tools/macro_depth.py).
; The same steps as format-number.g, and the same block in filament-profile/calibration-key.g
; and filament-profile/find-calibration-file.g - keep the three in step, the key names every
; calibration file. All variables are declared before the loop (DSF, var in a loop body).
var values = {global.filament_diameter[var.tool], global.nozzle_diameter[var.tool]}
var keys = {"", ""}
var i = 0
var text = ""
var negative = false
var dot = -1
var integer = ""
var decimals = ""
var whole = 0
var frac = 0
while iterations < 2
  set var.i = iterations
  ; RRF's own rendering keeps the decimals the value was written with (0.4 -> "0.4")
  set var.text = "" ^ var.values[var.i]
  set var.negative = (take(var.text, 1) == "-")
  if var.negative
    set var.text = drop(var.text, 1)
  set var.dot = find(var.text, ".")
  set var.integer = (var.dot == -1) ? var.text : take(var.text, var.dot)
  set var.decimals = (var.dot == -1) ? "" : drop(var.text, var.dot + 1)
  if #var.decimals <= 2
    while #var.decimals < 2
      set var.decimals = var.decimals ^ "0"
  else
    ; more decimals (a computed value, "0.4000000"): round only the fraction
    set var.whole = floor(abs(var.values[var.i]))
    set var.frac = {round((abs(var.values[var.i]) - var.whole) * 100)}
    if var.frac >= 100
      set var.frac = var.frac - 100
      set var.whole = var.whole + 1
    set var.integer = "" ^ var.whole
    set var.decimals = "" ^ var.frac
    while #var.decimals < 2
      set var.decimals = "0" ^ var.decimals
  set var.keys[var.i] = ((var.negative && abs(var.values[var.i]) > 0.005) ? "-" : "") ^ var.integer ^ "." ^ var.decimals
set global.result = var.keys[0] ^ "-" ^ var.keys[1]
