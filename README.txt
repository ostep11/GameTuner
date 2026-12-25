SM Tuner
========
Double-click  Start-GameTuner.bat

One window with three areas, picked at the top: Game tuner, Sensitivity and Monitor color match.
(File and folder names still say GameTuner, so installed copies keep updating.)

GAME TUNER

1. Your PC is detected once and saved (editable in the left card).
2. Pick a game tile. The app reads that game's REAL settings file.
3. (Optional but recommended) type your current average FPS to calibrate the estimates.
4. Scan & optimize -> review the list -> Apply checked changes.
   A backup is saved first; "Restore backup" undoes it. Close the game + launcher before applying.

Supported games (data\games.json): Call of Duty / Warzone, Rainbow Six Siege, Apex Legends.
"SURE?" column: High = value list/meaning verified from the game's own config file or docs.
Low = unverified, unticked by default.

Command line:  powershell -File GameTuner.ps1 -Cli                      (list games)
               powershell -File GameTuner.ps1 -Cli -GameId cod -Observed 110 [-Apply]
Your data (profile + backups): %LOCALAPPDATA%\GameTuner

TEACH SCALES (Rainbow Six Siege)
Siege stores graphics quality as bare numbers and does not say which is best. Select
Rainbow Six Siege, press "Teach scales", take a snapshot with the game closed, set one option
to its lowest value in-game, quit the game, then press "I set it to the lowest". The app finds
the number that changed and uses it from then on. Repeat per option. Only numbers the game
itself wrote are ever used. What it learned lives in %LOCALAPPDATA%\GameTuner\learned.

MONITOR COLOR MATCH
The "Monitor color match" area reads the picture settings of the monitor you like and shows
what to set your other monitors to: color preset, brightness, contrast, red / green / blue and
more, whatever each monitor lets the PC see. "Apply checked" writes them to the monitors after
saving the old values ("Undo" puts them back). "Match by eye" shows the same test colors on both
screens with live sliders, because two different panels can look different on the same numbers.
The suggestions also factor in each model: its rated brightness (data\monitors.json) and the
white it reports to Windows. These are factory figures, so finish with "Match by eye".
It needs DDC/CI turned on in each monitor's on-screen menu. A monitor without it gets a list of
percentages to type in with its buttons.
To print the list without opening the app:  powershell -File GameTuner.ps1 -MonitorReport

MOUSE SENSITIVITY
The "Sensitivity" area converts your sensitivity between Apex Legends,
Rainbow Six Siege and Call of Duty so a full turn covers the same distance on your mousepad.
Hip-fire only: aim-down-sights multipliers and field of view are not converted.
