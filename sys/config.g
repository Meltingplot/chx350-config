; Configuration file for Duet 3 (firmware version 3.6.1)
; executed by the firmware on start-up

M98 P"0:/sys/meltingplot/globals.g"                       ; Load Global Variables
M98 P"0:/sys/meltingplot/ce-declaration/e-stop.g"

; Led
M950 E0 C"led" Q3000000 T1 U60 ; create ARGB leds in waterpump and hood
M98 P"0:/sys/meltingplot/lib/set-led-color.g" C"yellow"

; Network Ethernet
;M551 P"meltingplot"                                    ; set password

; Drives
; disabled in closed loop mode as X and Y are driven by external drivers
M569 P0 S0                                              ; physical drive 0 goes backwards (left front)
M569 P1 S0                                              ; physical drive 1 goes forwards (left rear)
M569 P2 S0                                              ; physical drive 2 goes backwards (right rear)
M569 P3 S0                                              ; physical drive 3 goes backwards (rear front)

G4 S5                                                   ; wait for expansion boards

; wait for all boards to come up
while #boards < 7
  G4 P50
  if iterations > 200
    echo "Error: CAN Communication error! Abort!"
    M112

;          U 53.0 +------------------------------------+
;        X2 51.0 /                                    /|
;               /                                    / |
;              /                                    /  |
;      Y 52.0 +------------------------------------+   |
;     X1 50.0 |                                    |   |
;             |                                    |  /
;          Z2 |               front                | / Z3
;             |                                    |/
;        Z1   +------------------------------------+ Z4

; Configure the Duet 3 Expansion 1HCL board at CAN address 50 with a Duet 3 magnetic encoder, warn if 2 fullstep threshold exceeded, error if 4 full steps threshold exceeded.
M569.1 P50.0 T3 E6.0:20.0 S200 R160 I200 D0.08 V320 A160000 H0.3
if result != 0	
  echo "Error - abort!"	
  M112

M569 P50.0 D2 S1 ; Configure the motor on the Duet 3 Expansion 1HCL controller at can address 50 as being in open-loop drive mode (D2) and reversed (S0)

; Configure the Duet 3 Expansion 1HCL board at CAN address 51 with a Duet 3 magnetic encoder, warn if 2 fullstep threshold exceeded, error if 4 full steps threshold exceeded.
M569.1 P51.0 T3 E6.0:20.0 S200 R160 I200 D0.08 V320 A160000 H0.3
if result != 0	
  echo "Error - abort!"	
  M112

M569 P51.0 D2 S0 ; Configure the motor on the Duet 3 Expansion 1HCL controller at can address 51 as being in open-loop drive mode (D2) reversed (S1)

; Configure the Duet 3 Expansion 1HCL board at CAN address 52 with a Duet 3 magnetic encoder, warn if 2 fullstep threshold exceeded, error if 4 full steps threshold exceeded.
M569.1 P52.0 T3 E6.0:20.0 S200 R160 I120 D0.1 V240 A112000 H0.3
if result != 0	
  echo "Error - abort!"	
  M112

M569 P52.0 D2 S0 ; Configure the motor on the Duet 3 Expansion 1HCL controller at can address 51 as being in open-loop drive mode (D2) reversed (S1)

; Configure the Duet 3 Expansion 1HCL board at CAN address 53 with a Duet 3 magnetic encoder, warn if 2 fullstep threshold exceeded, error if 4 full steps threshold exceeded.
M569.1 P53.0 T3 E6.0:20.0 S200 R160 I120 D0.1 V240 A112000 H0.3
if result != 0	
  echo "Error - abort!"	
  M112

M569 P53.0 D2 S0 ; Configure the motor on the Duet 3 Expansion 1HCL controller at can address 51 as being in open-loop drive mode (D2) reversed (S1)

M569 P20.0 S1                                           ; physical drive 20.0 on toolboard goes forward (E0)

M400                                                    ; SBC specific wait

M584 X50.0:51.0 Y52.0 U53.0 Z0:1:2:3 E20.0              ; set drive mapping
if result != 0
  echo "Error: M584 failed!"
  M112
M400                                                    ; SBC specific wait

M669 K5 X1:1:0:-1 Y0:1:0:0 Z0:0:1:0 U0:0:0:1 S10 T0.1   ; select CoreIDX mode and enable segmentation

M400                                                    ; SBC specific wait

M350 E16 I1                                             ; configure microstepping with interpolation
M350 Z32 I1                                             ; configure microstepping with interpolation
M350 X64 Y64 U64 I0                                     ; configure microstepping without interpolation
M400                                                    ; SBC specific wait
M92 X320 Y320 Z1600 U320 E800                           ; set steps per mm
M400                                                    ; SBC specific wait

; General preferences
G90                                                     ; send absolute coordinates...
M83                                                     ; ...but relative extruder moves

M98 P"0:/sys/meltingplot/ce-declaration/operating-mode/default.g"

M593 P"zvd" F34 S0.07                                   ; cancel ringing at 34Hz, zvd covers a range from around 20 - 60 hz
                                                        ; do not use zvddd, ei2 or ei3 as the TOOL1LC can not handle the load of it in most cases.

; Axis Limits
M208 X0 Y0 Z0 U0 S1                                     ; set axis minima
M208 X880 Y422 Z945 U422 S0                             ; set axis maxima

; Endstops
M574 X2 S5                                              ; configure encoder endstop on high end on X
M574 Y1 S5                                              ; configure encoder endstop on low end on Y
M574 Z2 S4                                              ; configure sensorless endstop on high end of Z
M574 U2 S5                                              ; configure encoder endstop on high end on U

; Heaters
M950 H0 C"nil"                                          ; clear heater 0
M950 H1 C"nil"                                          ; clear heater 1

; Bed Heaters
M308 S0 P"temp0" Y"thermistor" T100000 B4598 C8.68e-08 A"bed" ; configure sensor 0 as thermistor on pin temp0
; Bed heater on out7 with sensor 0. W<power in W> tells the firmware that this is a powerful mains
; heater: it gets 0, 1/3, 2/3 or all half waves of the mains, to meet the flicker limits of
; EN 61000-3-3 (Meltingplot RRF PR #135). W takes one number: with a list (W1760:230:0.4:1, the
; syntax of the dropped PR #132) M950 fails and there is no bed heater. No Q together with W.
; Firmware without W ignores it and would clock the SSR with the default PWM frequency, so it gets Q:
; out7 then runs at 17.9 Hz, the slowest its timer can do. Fork versions: W comes with base 3.7.1+1,
; 3.7.1-rc.1+mp.N and everything before lack it. Stock firmware has no "mp.", and an unknown format
; counts as not having W. Each find() on a line of its own, see T8 below.
var fw = boards[0].firmwareVersion
var fw_fork = find(var.fw, "mp.")
var fw_35 = find(var.fw, "3.5")
var fw_36 = find(var.fw, "3.6")
var fw_370 = find(var.fw, "3.7.0")
var fw_371rc = find(var.fw, "3.7.1-")
if var.fw_fork >= 0 && var.fw_35 != 0 && var.fw_36 != 0 && var.fw_370 != 0 && var.fw_371rc != 0
  M950 H0 C"out7" T0 W1760                              ; 1760 W
else
  M118 P0 S{"Warning: firmware " ^ var.fw ^ " cannot follow the mains with the bed heater (M950 W) - flicker limits of EN 61000-3-3 not met"}
  M950 H0 C"out7" T0 Q0.5
M307 H0 R0.25 K0.1:0.000 D3.00 E1.35 S1.00 B0           ; disable bang-bang mode for the bed heater and set PWM limit
M140 P0 H0                                              ; map heater0 to bed
M143 H0 S120                                            ; set temperature limit for heater 0 to 120C
M570 H0 P5 T10 S10                                      ; Enable heater fault detection (Trigger Time 5sec, temp deviation 10°, cancel print after 10min) 

; Hotend
M308 S2 P"20.temp0" Y"pt1000" A"left"                   ; configure sensor 2 as PT1000 on pin 20.temp0
M950 H1 C"20.out0" T2                                   ; create nozzle heater output on out1 and map it to sensor 2
M143 H1 S300                                            ; set temperature limit for heater 2 to 300C
M307 H1 R1.962 K0.205:0.114 D5.81 E1.35 S1.00 B0 V24.0  ; disable bang-bang mode for the nozzle heater and set PWM limit
M570 H1 P10 T15 S10                                     ; Enable heater fault detection (Trigger Time 10sec, temp deviation 15°, cancel print after 10min)

; Fans
; Numbering follows the slicer convention: P0 = part cooling, P2 = auxiliary part
; cooling, P3 = exhaust / chamber fan. Machine internal fans start at P4 so that a
; slicer can never address them. P2 and P3 are optional hardware and only exist if
; enabled by has_aux_fan / has_exhaust_fan in global-override.g.
; The CHX 350 UI names each fan by its C"..." name - do not rename one (CLAUDE.md, "Fans
; and the CHX 350 UI").
M950 F0 C"!20.out1+out1.tach" Q250                      ; create fan 0 (part cooling fan) on pin 20.out1 and set its frequency
M106 P0 S0 H-1 C"part cooling"                          ; set fan 0 value. Thermostatic control is turned off
; Part cooling fan #2 has no PWM channel of its own - it is driven by the PWM of fan 0
; and 20.out2 only switches its lowside mosfet, i.e. it enables the fan. The mosfet must
; therefore always be on, hence the thermostatic setting on sensor 2 with T10 (= always).
M950 F1 C"20.out2+out2.tach" Q250                       ; create fan 1 (part cooling fan #2 enable) on pin 20.out2 and set its frequency
M106 P1 S1 H2 T10 L1.0 X1.0 C"part cooling #2"          ; keep the enable on whenever the hotend is above 10C
if global.has_aux_fan
  M950 F2 C"out2" Q250                                  ; create fan 2 (aux fan) on pin out2 and set its frequency
  M106 P2 S0 H-1 C"aux"                                 ; set fan 2 value. Thermostatic control is turned off
if global.has_exhaust_fan
  M950 F3 C"out1" Q250                                  ; create fan 3 (exhaust fan) on pin out1 and set its frequency
  M106 P3 S0 H-1 C"exhaust"                             ; set fan 3 value. Thermostatic control is turned off
M950 F4 C"out4+out4.tach" Q450                          ; create fan 4 (lower radiator fan) on pin out4 and set its frequency
M106 P4 S0 H2 T40 L1.0 X1.0 C"lower radiator"           ; set fan 4 value. Thermostatic control on sensor 2
M950 F5 C"out5+out5.tach" Q450                          ; create fan 5 (upper radiator fan) on pin out5 and set its frequency
M106 P5 S0 H2 T40 L1.0 X1.0 C"upper radiator"           ; set fan 5 value. Thermostatic control on sensor 2
M950 F6 C"!out6+out6.tach" Q250                         ; create fan 6 (water pump) on pin out6 and set its frequency
M106 P6 S0 H2 T40:100 L0.75 X1.0 C"water pump"          ; set fan 6 value. Thermostatic control on sensor 2

; Tools
M563 P0 D0 H1 F0                                        ; define tool 0
G10 P0 X0 Y0 Z0                                         ; set tool 0 axis offsets
M568 P0 R0 S0 A0                                        ; set initial tool 0 active and standby temperatures to 0C

M404 N{global.filament_diameter[0]}                     ; filament diameter of tool 0 (globals, machine-local, macro set-filament-diameter)
M200 D{global.filament_diameter[0]} S0                  ; set filament diameter, volumetric extrusion off

; Scanning Z probe
M558 K0 P11 C"60.i2c.ldc1612" F6000 T60000 R0.5 A2      ; set Z probe type to scanning z probe feed rate and travel speed
if result != 0
  echo "Error: M558 failed!"
  M112
M308 A"SZP coil" S4 Y"thermistor" P"60.temp0"           ; thermistor on coil
G31 K0 Z2 X23.2 Y12.3 P9000                             ; set Z probe trigger value, offset and trigger height
M98 P"0:/sys/meltingplot/z-probe/standard-mode.g"
M557 X{sensors.probes[0].offsets[0],move.axes[0].max-sensors.probes[0].offsets[0]} Y{sensors.probes[0].offsets[1],move.axes[1].max-sensors.probes[0].offsets[1]} P40:21                        ; define mesh grid

M376 H5                                                 ; taper out z correction over 5mm height

; Accelerometer
M955 P0 C"20.i2c.lis" I05                                          ; configure integrated accelerometer on the toolboard (CAN address 20), orientation verified on the machine
M955 P1 C"60.i2c.lis" I25                                          ; configure accelerometer on the scanning z probe (CAN address 60), orientation verified on the machine

M671 X-99.60:-99.60:940.40:940.40 Y58.85:388.50:388.50:58.85 S5          ; Z leadscrews are at (-99.60,58.85), (-99.60,388.50), (940.40,388.50) and (940.40, 58.85)


; Servo
M950 S6 C"out9" ; assign GPIO port 1 to out9 (Servo header), servo mode
M280 P6 S100  ; set 104deg servo position on GPIO port 1

M929 P"0:/sys/eventlog.log" S2                              ; Enable Event Logging

; Result of the emergency stop test of a monthly check, here so that it stands as soon as the
; machine is back. After the event log, which keeps the result, and after e-stop.g: the button is
; released by now, its M582 T2 would have halted the machine again otherwise.
M98 P"0:/sys/meltingplot/self-test/check-estop.g"
M98 P"0:/sys/meltingplot/self-test/check-dsf.g"             ; can the self-test start by itself?

; Process watchdogs as expression triggers (RRF 3.7, M581.1): RRF evaluates each expression
; itself on every main-loop pass and runs sys/trigger<N>.g when it turns true - see
; CLAUDE.md, "Expression triggers". Not CE: the e-stop and door triggers 2-4 are set up in
; ce-declaration/. A quote inside the expression is doubled, the lines carry no comment
; (G-code line limit 256). Cheap guard first - && and || short-circuit.
; No string literal in an expression: RRF copies it into the string heap on every pass, and
; T7 and T8 comparing with "processing" caused ~19 garbage collections/s. They gate on the job
; instead (R1, job.file.fileName) and their macros check "processing" themselves. A literal
; would also need firmware 3.7.0-rc.1+3-mp.4 or later (before it, it deadlocked the main task
; and reset the board).
; T5 Z stall watchdog: the deadline driver-stall.g armed for a Z homing passed, or lies > 30 s
; ahead; trigger5.g disarms it or halts. The deadline only changes where no lookup order can
; fire this: 0 -> armed (the guard reads 0 or the fresh deadline, neither passes) and back to 0
; only in trigger5.g, while the expression is already true. Each global. reference is a lookup
; of its own and the SBC task writes a set in between - driver-stall.g's former reset to 0
; after the guard halted one Z homing in four (CLAUDE.md, "Expression triggers").
M581.1 T5 P"global.z_motor_stall_deadline != 0 && (state.upTime > global.z_motor_stall_deadline || global.z_motor_stall_deadline > state.upTime + 30)" R0
; T7 MFM suppression expiry while a job is loaded - trigger7.g ends the window only while
; "processing" (a window survives a pause). The guard is 0 outside a job (print/finish.g).
M581.1 T7 P"global.mfm_suppress_until > 0 && state.upTime >= global.mfm_suppress_until" R1
; T8 machine tick every 10 s (trigger8.g): coolant loop, idle shut-off of the operator's fans,
; hours of operation and the self-test's schedule, every 60 s while printing the spool booking and the MFM
; flow-bias sample. A trigger macro made
; the machine "busy" until Meltingplot RRF 3.7.0+1.mp.4 (GCodes::DoingFileMacro exempts the
; Trigger channel since, like the daemon's), and busy restarts daemon.g's idle heater timer: a
; tick in idle would keep the heater cutoff - fire prevention - from ever firing. So the tick
; runs in idle only on that firmware or later; on older firmware it is gated on the job, as T8
; was before. Fork versions: 3.7.0-rc.X+Y-mp.N and 3.7.0-mp.N lack it, 3.7.0+1.mp.N has it from
; N = 4, a later base has it; mp.N starts at 1 again on every base, and stock firmware has no
; "mp." and never has it. An unknown format falls to the job gate - the safe side. The fork
; number is read digit by digit: its place in "0123456789", a second digit makes it 10 or more.
; Both find() run on lines of their own: a find() that && or || skips still throws
; "incompatible operand types" (RRF SetFindResult ignores the skip, and the skipped variable reads
; as null). On 2026-10-28 that left tick_idle false on mp.5, and DSF, which reports the error
; late, aborted config.g after ce-declaration.g - without the fan list and T9/T10 below.
; An empty second argument finds at 0, so d2 counts only with a second character.
var tick_idle = false
if find(var.fw, "mp.") >= 0
  if find(var.fw, "3.7.0+1.mp.") == 0
    var n = drop(var.fw, 11)
    var d1 = find("0123456789", take(var.n, 1))
    var d2 = find("0123456789", take(drop(var.n, 1), 1))
    set var.tick_idle = var.d1 >= 4 || (#var.n > 1 && var.d2 >= 0)
  else
    set var.tick_idle = find(var.fw, "3.7.0") != 0 && find(var.fw, "3.6") != 0 && find(var.fw, "3.5") != 0
; M581.1 takes the expression's value now as its initial state, and the trigger fires only on
; false -> true. config.g reaches this line more than 10 s after the start, so with tick_time
; still 0 the expression is true from the outset and never fires: start the clock here.
set global.tick_time = state.upTime
if var.tick_idle
  M581.1 T8 P"state.upTime - global.tick_time >= 10" R0
else
  M118 P0 S{"Warning: firmware " ^ var.fw ^ " counts trigger macros as busy - coolant watchdog and idle fan shut-off only while a job is loaded, self-test not scheduled"}
  M581.1 T8 P"job.file.fileName != null && state.upTime - global.tick_time >= 10" R1

M501                                                    ; load saved parameters from non-volatile memory
M98 P"0:/sys/overrides/machine-override"              ; Load Machine specific overrides
M98 P"0:/sys/meltingplot/ce-declaration/ce-declaration.g" ; Load CE Requirements

; Fans the operator may set in the CHX 350 UI: the part cooling fans of every tool and the
; aux fan, each once. Here at the end, so a tool machine-override defines counts as well.
var adjustable = vector(#fans, false)
while iterations < #tools
  if tools[iterations] != null
    var tool = iterations
    while iterations < #tools[var.tool].fans
      set var.adjustable[tools[var.tool].fans[iterations]] = true
if global.has_aux_fan
  set var.adjustable[2] = true
set global.fan_job_value = vector(#fans, 0.0)           ; pause.g and resume.g, indexed by fan number
set global.fan_adjustable = vector(0, 0)
while iterations < #var.adjustable
  if var.adjustable[iterations]
    set global.fan_adjustable = global.fan_adjustable ^ vector(1, iterations)

; Exhaust run-on, only with the exhaust fan. After ce-declaration.g, which creates the door
; inputs 2 and 3. Not CE: the door interlock is trigger4.g, which runs first (the lower number
; wins), and daemon.g - trigger9.g only sets the exhaust and must stay short.
; T9 every edge of both door switches (S0 opened, S1 closed): trigger9.g starts or extends
; the run-on, and ends a run-on a door started during a job when the doors close again.
; Clean cycle: the exhaust runs fan_exhaust_boot_run_on after the boot - set before T10, so
; T10 samples a deadline in the future as its initial value.
; T10 run-on end - trigger10.g gives the exhaust back to the job or switches it off. The
; guard only changes where no lookup order can fire it: 0 -> armed (in the future), armed ->
; later or -> now, and back to 0 only in trigger10.g while the expression is already true
; (CLAUDE.md, "Expression triggers"). It fires once per run-on; the busy status of its macro
; restarts daemon.g's idle timer once.
if global.has_exhaust_fan
  M581 T9 P2:3 S0 R0
  M581 T9 P2:3 S1 R0
  if global.fan_exhaust_boot_run_on > 0
    set global.fan_exhaust_until = state.upTime + global.fan_exhaust_boot_run_on
    M106 P3 S1                                          ; clean cycle after the boot
  M581.1 T10 P"global.fan_exhaust_until > 0 && state.upTime >= global.fan_exhaust_until" R0
