; filament-profile/find-calibration-file.g
; Resolves which file of a filament profile describes the installed hardware, with the
; fallback chain for files written before the key carried the filament diameter:
;   1. filaments/<S>/<F>-<filament>-<nozzle>.g   the current key (filament-profile/calibration-key.g)
;   2. filaments/<S>/<F>-<nozzle>.g              nozzle-only key, ONLY while the tool runs
;                                                2.85 mm filament: every file of that era
;                                                was measured with 2.85 mm, so on a 1.75 mm
;                                                tool it would be a silent wrong hit
;   3. filaments/<S>/<F>.g                       unsuffixed, from before the per-nozzle split
;   M98 P"0:/sys/meltingplot/filament-profile/find-calibration-file.g" S"<filament name>" F"config-auto-nle" T0
; F is the base name (config-auto-esteps, config-auto-nle, config-auto-pa, nozzle),
; T<tool> is optional and defaults to the current tool. The full path of the first file
; that exists is handed back in global.result, "" when none does - read it on the next
; line (RRF macros cannot return a value; global.result is only valid right after the
; call). Readers: tpost0.g (loads the three calibration results), filament-profile/apply-nozzle-file.g,
; filament/load-procedure.g (is an NLE calibration present?), filament-profile/create-nozzle-file.g and
; macro create-filament-profile (does the profile already describe this hardware?).
; The key format lives in filament-profile/calibration-key.g; it is repeated here because the fallback
; needs the nozzle half on its own and RRF has no substring operator.

if global.debug
  echo "filament-profile/find-calibration-file.g"

if !exists(param.S) || !exists(param.F) || param.S == "" || param.F == ""
  M118 P0 S"Error: filament-profile/find-calibration-file.g: missing S (filament) or F (base name) parameter"
  set global.result = ""
  M99

var tool = exists(param.T) ? ((param.T == 1) ? 1 : 0) : min(max(state.currentTool, 0), 1)
var base = "0:/filaments/" ^ param.S ^ "/" ^ param.F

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
var fkey = var.keys[0]
var nkey = var.keys[1]

set global.result = ""
if fileexists(var.base ^ "-" ^ var.fkey ^ "-" ^ var.nkey ^ ".g")
  set global.result = var.base ^ "-" ^ var.fkey ^ "-" ^ var.nkey ^ ".g"
elif var.fkey == "2.85" && fileexists(var.base ^ "-" ^ var.nkey ^ ".g")
  set global.result = var.base ^ "-" ^ var.nkey ^ ".g"
elif fileexists(var.base ^ ".g")
  set global.result = var.base ^ ".g"
