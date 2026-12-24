#SingleInstance force
#Persistent

; Ctrl+Tab shows or hides Herdr. Only while Herdr is running: with it
; closed, Ctrl+Tab is not taken, so other apps get it (browser tabs) and
; Herdr is not started.
global HerdrExe := "herdr-app.exe"

; A hidden Herdr still counts as running.
DetectHiddenWindows, On

#If WinExist("ahk_exe " HerdrExe)
^Tab::
If (IsWindowVisible(HerdrExe) && WinActive("ahk_exe " HerdrExe)) {
    WinHide, ahk_exe %HerdrExe%
} Else {
    WinShow, ahk_exe %HerdrExe%
    WinActivate, ahk_exe %HerdrExe%
}
Return
#If

IsWindowVisible(pProcessName) {
	DetectHiddenWindows, On
	static WS_VISIBLE := 0x10000000
	WinGet, Style, Style, % "ahk_exe " pProcessName
	return (Style & WS_VISIBLE)
}
