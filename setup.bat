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
:: Close after the elevated handoff (2) so this window doesn't cover setup.
set "RC=%errorlevel%"
echo %cmdcmdline% | find /i "%~nx0" >nul
if not errorlevel 1 if not !RC!==2 if !RC! GEQ 1 (
    echo.
    echo Press any key to continue.
    pause >nul
)

endlocal & exit /b %RC%

:FindPwsh
set "PWSH="
where pwsh >nul 2>&1 && set "PWSH=pwsh"
if not defined PWSH if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
exit /b 0
