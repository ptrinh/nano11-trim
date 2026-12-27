# nano11-cleanup.ps1 - small repeat cleanup, installed by nano11-trim.ps1.
# Runs as SYSTEM at startup and at each sign-in, so accounts created later are cleaned too. Writes no log.
$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'SilentlyContinue'

# Apps that come back for new users.
# Do not call Get-AppxProvisionedPackage here: it starts DISM, which keeps TrustedInstaller and TiWorker busy after every boot.
foreach ($a in 'Microsoft.Xbox.TCUI', 'Microsoft.XboxSpeechToTextOverlay', 'MicrosoftWindows.Client.WebExperience', 'Microsoft.ScreenSketch', 'Microsoft.XboxIdentityProvider') {
    foreach ($p in @(Get-AppxPackage -AllUsers -Name $a)) { Remove-AppxPackage -Package $p.PackageFullName -AllUsers }
}

# The language installer always fails on nano11, and then starts a component store repair:
# about 20 minutes at 100% of one core after every boot.
Get-ScheduledTask -TaskPath '\Microsoft\Windows\LanguageComponentsInstaller\' | Where-Object State -ne 'Disabled' | Disable-ScheduledTask | Out-Null

# "Resume from phone". Stop the process only: renaming or replacing the file shows an error box at every sign-in.
Get-Process CrossDeviceResume | Stop-Process -Force

# Windows temp files older than one day
$old = (Get-Date).AddDays(-1)
Get-ChildItem 'C:\Windows\Temp' -Force -Recurse -File | Where-Object LastWriteTime -lt $old | Remove-Item -Force
