@echo off
setlocal enabledelayedexpansion

if not exist "%~dp0_setup.ps1" (
    echo Error: _setup.ps1 not found
    pause
    exit /b 1
)

:: Elevate only the UAC change. Both WinGet phases stay in the original session.
echo Setting UAC to Never notify...
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0helpers\set-uac.ps1"
if errorlevel 1 (
    echo UAC configuration failed or was cancelled. Setup stopped.
    pause
    exit /b 1
)

:: ----------------------------------------
:: Locate PowerShell 7
:: ----------------------------------------
call :FindPwsh

:: winget may install the MSIX (pwsh alias on PATH) or the MSI
:: (%ProgramFiles%\PowerShell\7). PATH in this process won't reflect a fresh
:: MSI install, so :FindPwsh checks both before and after installing.
if not defined PWSH (
    echo PowerShell 7 not found. Installing...
    where winget >nul 2>&1
    if errorlevel 1 (
        echo Error: winget not found. Install "App Installer" from the Microsoft Store first.
        pause
        exit /b 1
    )
    winget install --id Microsoft.PowerShell --source winget --silent --accept-package-agreements --accept-source-agreements
    call :FindPwsh
    if not defined PWSH (
        echo Error: PowerShell 7 install failed or pwsh not found.
        pause
        exit /b 1
    )
)

:: ----------------------------------------
:: Launch setup
:: ----------------------------------------
echo Starting setup...
"!PWSH!" -NoProfile -ExecutionPolicy Bypass -File "%~dp0_setup.ps1"

:: ----------------------------------------
:: Hold a double-clicked window open
:: ----------------------------------------
:: _setup.ps1 exits 2 when it hands off to the elevated window and 1 when it
:: stops early. A double-click starts this through 'cmd /c', so the window
:: closes with the batch and its output would go with it; a batch typed at a
:: prompt leaves its output in the terminal. cmdcmdline carries this batch's
:: name only in the launched shape, not in the prompt.
set "RC=%errorlevel%"
echo %cmdcmdline% | find /i "%~nx0" >nul
if not errorlevel 1 if !RC! GEQ 1 (
    echo.
    echo Press any key to continue.
    pause >nul
)

endlocal
goto :eof

:FindPwsh
set "PWSH="
where pwsh >nul 2>&1 && set "PWSH=pwsh"
if not defined PWSH if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
exit /b 0
