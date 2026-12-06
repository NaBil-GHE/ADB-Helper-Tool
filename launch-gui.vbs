' Silent direct launcher for ADB Helper Workbench (Windows — no console window)
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
shell.Run "pythonw """ & scriptDir & "\adb-helper-gui.py""", 0, False
