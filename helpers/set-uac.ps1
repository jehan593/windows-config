# Runs under built-in Windows PowerShell before WinGet installs PowerShell 7.
$ErrorActionPreference = 'Stop'
$uacKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$current = Get-ItemProperty -Path $uacKey
if ($current.ConsentPromptBehaviorAdmin -eq 0 -and $current.PromptOnSecureDesktop -eq 0) { return }

$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
    $child = Start-Process "$PSHOME\powershell.exe" -Verb RunAs -ArgumentList $arguments -Wait -PassThru
    exit $child.ExitCode
}

. "$PSScriptRoot\preference-state.ps1"
foreach ($name in 'ConsentPromptBehaviorAdmin','PromptOnSecureDesktop') {
    $null = Set-TrackedRegistryValue $uacKey $name DWord 0
}
