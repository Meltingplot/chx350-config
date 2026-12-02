; filament-profile/store-index.g
; Adds filament profiles that exist on the machine to sys/generated/filament-profiles.csv,
; the machine's part of the profile list that filament-profile/read-index.g builds, and
; leaves global.filament_profiles holding the whole list. It adds the profile named in S
; and every profile loaded in an extruder, each unless it is listed already.
;   M98 P"0:/sys/meltingplot/filament-profile/store-index.g" [S"<profile name>"]
; The loaded profiles are what lists a profile that was created before this index existed
; (in DWC, by hand, or on 3.6): RRF cannot list 0:/filaments, so a name only reaches the
; index once something hands it over, and a loaded filament's name is in the object model.
; Hence the material choices call this file instead of read-index.g: macro change-filament
; and the residue question of macro set-nozzle-diameter. Not from tpost0.g or
; filament-profile/regenerate.g: on the load path that chain would pass RRF's 10 nested
; macros. Callers with S: macros create-filament-profile and repair-filament-profile, and
; the "Anderes Profil" choice of macro change-filament, which lists a profile that is
; neither shipped nor loaded once its name has been typed in.
; Only a name whose temps.g exists is stored: read-index.g lists only profiles that have
; one, so a name checked before would not be found and a shipped profile would be listed
; twice.
; The file is one CSV line of quoted names that only grows: each name is appended with
; echo >>> (no newline), so fileread() always reads the whole list as the first line. A
; name with a double quote is not stored - it would have to be doubled, and RRF has no
; string replace; such a profile is still loaded through "Anderes Profil".

if global.debug
  echo "filament-profile/store-index.g"

M98 P"0:/sys/meltingplot/filament-profile/read-index.g"

; the candidates: S first, then the filament of each extruder (null or "" = none loaded)
var file = "0:/sys/generated/filament-profiles.csv"
var name = ""
var listed = false
var sep = ""
if exists(param.S)
  set var.name = param.S
while iterations <= #move.extruders
  if iterations > 0
    set var.name = move.extruders[iterations - 1].filament
  if var.name == null
    continue
  if var.name == ""
    continue
  if find(var.name, """") >= 0
    M118 P0 S{"Warning: filament profile '" ^ var.name ^ "' has a double quote in its name - not added to the profile list"}
    continue
  if !fileexists("0:/filaments/" ^ var.name ^ "/temps.g")
    continue
  set var.listed = false
  while iterations < #global.filament_profiles
    if global.filament_profiles[iterations] == var.name
      set var.listed = true
      break
  if var.listed
    continue
  set var.sep = fileexists(var.file) ? "," : ""
  echo >>>{var.file} var.sep ^ """" ^ var.name ^ """"
  set global.filament_profiles = global.filament_profiles ^ vector(1, var.name)
