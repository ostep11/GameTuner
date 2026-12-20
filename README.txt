GameTuner
=========
Double-click  Start-GameTuner.bat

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

MOUSE SENSITIVITY
"Mouse sensitivity" (top of the left panel) converts your sensitivity between Apex Legends,
Rainbow Six Siege and Call of Duty so a full turn covers the same distance on your mousepad.
Hip-fire only: aim-down-sights multipliers and field of view are not converted.
