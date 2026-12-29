# Keel privacy policy

Keel runs entirely on your computer and does not collect any data.

## Data the app reads

- Keel reads only the footage you open: video, audio, metadata and gyro data.
- DJI flight data may contain the serial numbers of the camera and the transmitter. Keel uses them only to recognize the gyro version and does not send them anywhere.

## Network connections

- Keel does not connect to the internet. It has no analytics, telemetry, ads, accounts or automatic updates.
- On macOS it runs in the sandbox without network permission, so the system blocks connections as well.
- On Windows, if the system cannot open HEVC video, Keel offers a button that opens the Microsoft Store page of the missing extension. The page opens only when you click it.

## Files on disk

- The original footage is never changed, moved or deleted.
- During an export, the unfinished file sits in the app's temporary folder, which only your user account can access. It is removed when the export finishes, is cancelled or fails, and when the app quits. After a crash, the next launch removes it.
- You can remove the same files with "Clear temporary files" in Diagnostics / Advanced.
- On Windows, temporary files are stored in `%LOCALAPPDATA%\Keel\Temp` and the selected language in `%LOCALAPPDATA%\Keel\settings.json`. The portable version uses the `Data` folder next to `Keel.exe`. Uninstalling Keel removes the `%LOCALAPPDATA%\Keel` folder.
- Keel remembers the language you select. macOS may remember the window position and the last folder you chose. Keel does not keep a list of opened footage.

## GPS location

- If the footage contains a location in its metadata, Keel leaves it out of the finished file. On macOS it is kept only if you select that option before exporting. The Windows version never copies it.

## Diagnostic report

- The report is created only when you save it, and it stays where you put it.
- It contains no file name, paths, location or full serial numbers.

## Author

Sebastian Jętczak

This document should be reviewed by a lawyer before the app is sold.
