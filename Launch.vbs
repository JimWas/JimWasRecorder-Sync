' Starts JimWasRecorder Sync without a console window. Extra arguments (e.g. -Minimized) are passed through.
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
args = ""
For Each a In WScript.Arguments : args = args & " " & a : Next
CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\JimWasRecorderSync.ps1""" & args, 0, False
