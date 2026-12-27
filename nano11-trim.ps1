<#
.SYNOPSIS
    Trims an installed nano11 (Windows 11 25H2) virtual machine further, and makes the Microsoft Store able to install apps.

.DESCRIPTION
    For throwaway or lab VMs that you can roll back. There is no undo: TAKE A SNAPSHOT FIRST.
    Run it from an elevated PowerShell. It restarts itself as SYSTEM, prints what it does, and needs a reboot at the end.

.PARAMETER DryRun
    Only list what would be done. Changes nothing.

.PARAMETER VM
    Also turn off printing, audio, Bluetooth and SMB file sharing, and remove unused drivers
    (Wi-Fi, physical network cards, Bluetooth, cameras, sensors, modems, printers).

.PARAMETER NoStore
    Do not repair the Microsoft Store. Also removes C:\Windows\UUS and leaves the update services off.

.PARAMETER DisableFirewall
    Turn Windows Firewall off. Only allowed with -NoStore, because app installation needs the firewall service.

.PARAMETER DisableMitigations
    Turn off the Spectre/Meltdown mitigations. Never use it on a machine that runs untrusted code.

.PARAMETER NoCompress
    Skip the NTFS (CompactOS/LZX) compression step, which is the slowest one.

.PARAMETER Yes
    Do not ask for confirmation.

.PARAMETER Force
    Run even if this does not look like nano11.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\nano11-trim.ps1 -VM -DryRun
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\nano11-trim.ps1 -VM
#>
[CmdletBinding()]
param(
    [switch]$DryRun, [switch]$VM, [switch]$NoStore, [switch]$DisableFirewall, [switch]$DisableMitigations,
    [switch]$NoCompress, [switch]$Yes, [switch]$Force
)
$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'SilentlyContinue'

$Svc = 'HKLM:\SYSTEM\CurrentControlSet\Services'
$InstallDir = 'C:\Program Files\nano11-trim'     # not ProgramData: ordinary users must not be able to edit a script that SYSTEM runs
$me = [Security.Principal.WindowsIdentity]::GetCurrent()

# ---------------------------------------------------------------- checks
if ($DisableFirewall -and -not $NoStore) { 'ERROR: -DisableFirewall needs -NoStore (the Store cannot install apps without the firewall service).'; exit 1 }
if (-not (New-Object Security.Principal.WindowsPrincipal $me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { 'ERROR: run this from an elevated PowerShell.'; exit 1 }
if (-not (Test-Path "$PSScriptRoot\nano11-cleanup.ps1")) { 'ERROR: nano11-cleanup.ps1 must be in the same folder.'; exit 1 }
# nano11 strips the component store to a few hundred folders; a normal Windows has well over ten thousand
$sxs = @(Get-ChildItem 'C:\Windows\WinSxS' -Directory).Count
if ($sxs -gt 5000 -and -not $Force) { "ERROR: this does not look like nano11 (WinSxS has $sxs folders). Use -Force to run anyway."; exit 1 }
if (-not $DryRun -and -not $Yes) {
    'This permanently removes parts of Windows. Take a snapshot of the VM first.'
    if ((Read-Host 'Type YES to continue') -cne 'YES') { 'Cancelled.'; exit 1 }
}

# ---------------------------------------------------------------- run again as SYSTEM through a one-time task
if ($me.User.Value -ne 'S-1-5-18') {
    $out = "C:\Windows\Temp\nano11-trim-$([guid]::NewGuid().ToString('N')).txt"
    $sw = @('-Yes'); foreach ($n in 'DryRun','VM','NoStore','DisableFirewall','DisableMitigations','NoCompress','Force') { if ((Get-Variable $n).Value) { $sw += "-$n" } }
    $arg = '-NoProfile -ExecutionPolicy Bypass -Command "& ''{0}'' {1} *> ''{2}''"' -f $PSCommandPath.Replace("'", "''"), ($sw -join ' '), $out
    Register-ScheduledTask -TaskName 'nano11-trim-once' -Force -User 'SYSTEM' -RunLevel Highest -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg) | Out-Null
    Start-ScheduledTask -TaskName 'nano11-trim-once'
    'Running as SYSTEM. This can take several minutes...'
    do { Start-Sleep 3 } while ((Get-ScheduledTask -TaskName 'nano11-trim-once').State -eq 'Running')
    Unregister-ScheduledTask -TaskName 'nano11-trim-once' -Confirm:$false
    Get-Content $out; Remove-Item $out -Force
    exit
}

# ---------------------------------------------------------------- helpers
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public class N11 {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool MoveFileEx(string a, string b, int f);
  [StructLayout(LayoutKind.Sequential, Pack=1)] struct TP { public int c; public long l; public int a; }
  [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr p, int a, out IntPtr t);
  [DllImport("advapi32.dll", CharSet=CharSet.Unicode)] static extern bool LookupPrivilegeValue(string s, string n, out long l);
  [DllImport("advapi32.dll")] static extern bool AdjustTokenPrivileges(IntPtr t, bool d, ref TP n, int l, IntPtr p, IntPtr r);
  public static void Enable(string n) { IntPtr t; OpenProcessToken((IntPtr)(-1), 0x28, out t); TP p = new TP(); p.c = 1; p.a = 2; LookupPrivilegeValue(null, n, out p.l); AdjustTokenPrivileges(t, false, ref p, 0, IntPtr.Zero, IntPtr.Zero); }
}
'@
function UsedMB { [int]((Get-PSDrive C).Used / 1MB) }
function SizeMB($p) { [int]((Get-ChildItem -LiteralPath $p -Recurse -Force -File | Measure-Object Length -Sum).Sum / 1MB) }

# Delete a file or folder even if TrustedInstaller owns it. Files in use are deleted at the next boot.
function Nuke($path, [switch]$KeepDir, [switch]$Quiet) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    $isDir = (Get-Item -LiteralPath $path -Force).PSIsContainer
    $mb = if ($isDir) { SizeMB $path } else { [int]((Get-Item -LiteralPath $path -Force).Length / 1MB) }
    if ($DryRun) { "  would delete {0,5} MB  {1}" -f $mb, $path; return }
    if ($isDir) {
        takeown /f $path /r /d y /a 2>&1 | Out-Null
        icacls $path /grant '*S-1-5-18:(OI)(CI)F' /t /c /q 2>&1 | Out-Null
    } else {
        takeown /f $path /a 2>&1 | Out-Null
        icacls $path /grant '*S-1-5-18:F' /c /q 2>&1 | Out-Null
    }
    if ($isDir -and $KeepDir) { Get-ChildItem -LiteralPath $path -Force | Remove-Item -Recurse -Force } else { Remove-Item -LiteralPath $path -Recurse -Force }
    $pending = 0
    if (Test-Path -LiteralPath $path) {
        $rest = if ($isDir) { @(Get-ChildItem -LiteralPath $path -Recurse -Force -File | ForEach-Object FullName) } else { @($path) }
        foreach ($f in $rest) { if ([N11]::MoveFileEx($f, $null, 4)) { $pending++ } }
    }
    if (-not $Quiet -or $pending) { "  deleted      {0,5} MB  {1}{2}" -f $mb, $path, $(if ($pending) { " ($pending file(s) in use, deleted at next boot)" }) }
}

# Some registry keys belong to TrustedInstaller: take ownership, then let SYSTEM write.
function OwnKey($sub) {
    [N11]::Enable('SeTakeOwnershipPrivilege'); $sys = New-Object Security.Principal.SecurityIdentifier 'S-1-5-18'
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub, 'ReadWriteSubTree', 'TakeOwnership')
    $a = $k.GetAccessControl('None'); $a.SetOwner($sys); $k.SetAccessControl($a); $k.Close()
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub, 'ReadWriteSubTree', 'ChangePermissions')
    $a = $k.GetAccessControl(); $a.AddAccessRule((New-Object Security.AccessControl.RegistryAccessRule $sys, 'FullControl', 'Allow')); $k.SetAccessControl($a); $k.Close()
}

# sc.exe tells the service manager at once; protected services refuse it, so fall back to the registry.
function SetStart($name, $mode) {
    if (-not (Test-Path "$Svc\$name")) { return }
    if ($DryRun) { "  would set service $name to $mode"; return }
    $num = @{ auto = 2; demand = 3; disabled = 4 }[$mode]
    sc.exe config $name start= $mode 2>&1 | Out-Null
    if ((Get-ItemProperty "$Svc\$name").Start -ne $num) { Set-ItemProperty "$Svc\$name" -Name Start -Value $num -Type DWord }
    if ((Get-ItemProperty "$Svc\$name").Start -ne $num) { OwnKey "SYSTEM\CurrentControlSet\Services\$name"; Set-ItemProperty "$Svc\$name" -Name Start -Value $num -Type DWord }
    # Only stop user-mode services, and do not wait: stopping a kernel driver such as NetBT never returns. The reboot does the rest.
    if ($mode -eq 'disabled' -and (Get-ItemProperty "$Svc\$name").Type -ge 16) { sc.exe stop $name 2>&1 | Out-Null }
    "  service {0,-22} {1}{2}" -f $name, $mode, $(if ((Get-ItemProperty "$Svc\$name").Start -ne $num) { '  FAILED' })
}
function SetReg($key, $name, $value, $type = 'DWord') {
    if ($DryRun) { "  would set $key\$name = $value"; return }
    if (-not (Test-Path $key)) { New-Item $key -Force | Out-Null }
    Set-ItemProperty $key -Name $name -Value $value -Type $type
}

$before = UsedMB
"== nano11-trim $(if ($DryRun) { '(DRY RUN) ' })- C: uses $before MB"

# ---------------------------------------------------------------- 1. apps
'1. Apps'
SetStart 'camsvc' 'demand'                       # removing apps needs the Capability Access Manager
if (-not $DryRun) { Start-Service camsvc }
$apps = 'Microsoft.Xbox.TCUI', 'Microsoft.XboxSpeechToTextOverlay', 'MicrosoftWindows.Client.WebExperience', 'Microsoft.ScreenSketch', 'Microsoft.XboxIdentityProvider'
$prov = @(if ((Get-ItemProperty "$Svc\TrustedInstaller").Start -ne 4) { Get-AppxProvisionedPackage -Online })
# "Not removable" system apps: they must be marked end-of-life for each user first.
# OOBE and CloudExperienceHost stay, so that new users can still sign in.
$sysApps = 'MicrosoftWindows.Client.CoreAI', 'MicrosoftWindows.Client.AIX', 'Microsoft.MicrosoftEdgeDevToolsClient', 'Microsoft.Windows.ContentDeliveryManager',
           'Windows.PrintDialog', 'Microsoft.Windows.PrintQueueActionCenter', 'Microsoft.BioEnrollment', 'Microsoft.Windows.SecureAssessmentBrowser',
           'Microsoft.Windows.NarratorQuickStart', 'Microsoft.Windows.AugLoop.CBS', 'Microsoft.ECApp', 'Microsoft.Windows.ParentalControls',
           'Microsoft.XboxGameCallableUI', 'Microsoft.Windows.XGpuEjectDialog', 'Microsoft.Windows.PeopleExperienceHost', 'Microsoft.Windows.CapturePicker',
           'Microsoft.Windows.AssignedAccessLockApp', 'Microsoft.Windows.Apprep.ChxApp', 'Windows.CBSPreview'
$appx = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore'
$sids = @('S-1-5-18') + @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' | ForEach-Object PSChildName | Where-Object { $_ -like 'S-1-5-21-*' })
foreach ($a in $apps + $sysApps) {
    foreach ($p in @(Get-AppxPackage -AllUsers -Name $a)) {
        $loc = $p.InstallLocation; $system = $sysApps -contains $a
        if ($DryRun) { "  would remove $a"; continue }
        $prov | Where-Object DisplayName -eq $a | ForEach-Object { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName | Out-Null }
        if ($system) { foreach ($sid in $sids) { New-Item "$appx\EndOfLife\$sid\$($p.PackageFullName)" -Force | Out-Null } }
        New-Item "$appx\Deprovisioned\$($p.PackageFamilyName)" -Force | Out-Null
        try { Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop; $ok = $true } catch { $ok = $false }
        "  {0,-46} {1}" -f $a, $(if ($ok) { 'removed' } else { 'FAILED' })
        if ($ok -and $system -and $loc -like 'C:\Windows\SystemApps\*') { Nuke $loc -Quiet }
    }
}

# ---------------------------------------------------------------- 2. scheduled tasks
'2. Scheduled tasks (Microsoft tasks only, except the list to keep)'
$keep = '\TextServicesFramework\MsCtfMonitor', '\Time Synchronization\*', '\Time Zone\*', '\SoftwareProtectionPlatform\*',
        '\Wininet\CacheTask', '\Task Manager\Interactive', '\Shell\CreateObjectTask', '\License Manager\*'
$n = 0; $fail = @()
foreach ($t in Get-ScheduledTask -TaskPath '\Microsoft\*' | Where-Object State -ne 'Disabled') {
    $name = ($t.TaskPath + $t.TaskName) -replace '^\\Microsoft\\Windows', ''
    if ($keep | Where-Object { $name -like $_ }) { continue }
    if ($DryRun) { $n++; continue }
    if ($t.State -eq 'Running') { $t | Stop-ScheduledTask }
    if ($t | Disable-ScheduledTask 2>$null) { $n++ } else { $fail += $name }
}
"  $(if ($DryRun) { 'would disable' } else { 'disabled' }) $n task(s)$(if ($fail) { "; could not disable: $($fail -join '; ')" })"

# ---------------------------------------------------------------- 3. logging
'3. Background logging (error and crash logs stay, 1 MB each)'
$n = 0
foreach ($k in Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\WMI\Autologger' | Where-Object PSChildName -notlike 'EventLog-*') {
    if ((Get-ItemProperty $k.PSPath).Start -ne 1) { continue }
    $n++; if ($DryRun) { continue }
    Set-ItemProperty $k.PSPath -Name Start -Value 0 -Type DWord
    if ((Get-ItemProperty $k.PSPath).Start -eq 1) { OwnKey "SYSTEM\CurrentControlSet\Control\WMI\Autologger\$($k.PSChildName)"; Set-ItemProperty $k.PSPath -Name Start -Value 0 -Type DWord }
    logman stop $k.PSChildName -ets | Out-Null
}
"  ETW autologgers off: $n"
$keepLog = 'Microsoft-Windows-WER-*', 'Microsoft-Windows-WHEA*', 'Microsoft-Windows-Kernel-WHEA*', 'Microsoft-Windows-TerminalServices-*', 'Windows PowerShell'
$ses = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession; $nOff = 0; $nKeep = 0; $on = @{}
foreach ($l in Get-WinEvent -ListLog * | Where-Object IsEnabled) {
    $k = $l.LogType -eq 'Administrative' -or ($keepLog | Where-Object { $l.LogName -like $_ })
    if ($k) { $nKeep++ } else { $nOff++ }
    if ($DryRun) { continue }
    try {
        if ($l.RecordCount) { $ses.ClearLog($l.LogName) }
        if ($k) { $l.MaximumSizeInBytes = 1052672; $l.LogMode = 'Circular' } else { $l.IsEnabled = $false }
        $l.SaveChanges()
    } catch { }
}
"  event log channels kept: $nKeep, off: $nOff"
if (-not $DryRun) {
    Get-WinEvent -ListLog * | Where-Object IsEnabled | ForEach-Object { $on[[Environment]::ExpandEnvironmentVariables($_.LogFilePath).ToLower()] = 1 }
    if ($on.Count -ge 10) { Get-ChildItem 'C:\Windows\System32\winevt\Logs' -File -Filter *.evtx | Where-Object { -not $on[$_.FullName.ToLower()] } | Remove-Item -Force }
}
# WerSvc must be able to start, or application crashes are not logged at all. Nothing is sent or queued.
SetStart 'WerSvc' 'demand'
foreach ($v in 'DontShowUI', 'DontSendAdditionalData', 'DisableArchive', 'DisableQueue') { SetReg 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' $v 1 }
$logs = @(Get-ChildItem 'C:\Windows\System32\LogFiles', 'C:\Windows\System32\SleepStudy' -Recurse -File -Force -Include *.etl, *.etl.*, *.log)
"  old log files $(if ($DryRun) { 'to delete' } else { 'deleted' }): $($logs.Count) ($([int](($logs | Measure-Object Length -Sum).Sum / 1MB)) MB)"
if (-not $DryRun) { $logs | ForEach-Object { Nuke $_.FullName -Quiet } }

# ---------------------------------------------------------------- 4. files
'4. Files that are not needed'
Nuke 'C:\Windows\Boot'                           # templates for bcdboot; the installed boot files are on the EFI partition
Nuke 'C:\Windows\Media' -KeepDir
foreach ($d in 'C:\Program Files\Windows Defender', 'C:\Program Files (x86)\Windows Defender', 'C:\Program Files\Windows Defender Advanced Threat Protection',
               'C:\ProgramData\Microsoft\Windows Defender', 'C:\ProgramData\Microsoft\Windows Defender Advanced Threat Protection', 'C:\ProgramData\Microsoft\Windows Security Health') { Nuke $d }
Get-ChildItem 'C:\Windows\assembly' -Directory -Filter 'NativeImages_*' | ForEach-Object { Nuke $_.FullName -KeepDir }
SetReg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'EnableSmartScreen' 0
SetReg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'SmartScreenEnabled' 'Off' 'String'
if (-not $DryRun) { Get-Process smartscreen | Stop-Process -Force }
foreach ($d in 'C:\Windows\System32', 'C:\Windows\SysWOW64') {
    foreach ($f in 'edgehtml.dll', 'mshtml.dll', 'mshtml.tlb', 'Chakra.dll', 'BingMaps.dll', 'Windows.Media.Protection.PlayReady.dll', 'Microsoft.Media.PlayReady.Appraiser.dll',
                   'smartscreen.exe', 'smartscreen.dll', 'smartscreenps.dll', 'diagtrack.dll', 'tellib.dll', 'aitstatic.exe', 'CompatTelRunner.exe', 'appraiser.dll',
                   'invagent.dll', 'devinv.dll', 'aeinv.dll', 'generaltel.dll', 'acmigration.dll') { Nuke "$d\$f" }
}
Nuke 'C:\Windows\SystemResources\BingMaps.dll.mun'
Nuke 'C:\Windows\SystemResources\directml_arm64.dll.mun'

# ---------------------------------------------------------------- 5. services
'5. Services'
foreach ($s in 'WinDefend', 'WdNisSvc', 'Sense', 'MDCoreSvc', 'webthreatdefsvc', 'webthreatdefusersvc', 'SecurityHealthService', 'wscsvc', 'ShellHWDetection',
               'MsLldp', 'lltdio', 'rspndr', 'lltdsvc', 'NetBT', 'NetBIOS', 'lmhosts', 'CSC', 'CscService') { SetStart $s 'disabled' }
SetReg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0
SetReg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0
if (-not $DryRun) {
    foreach ($h in (Get-ChildItem Registry::HKEY_USERS | Where-Object Name -match 'S-1-5-21-[\d-]+$')) {
        $r = "Registry::$($h.Name)\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"
        (Get-Item $r).Property | Where-Object { $_ -like 'MicrosoftEdgeAutoLaunch_*' } | ForEach-Object { Remove-ItemProperty $r $_ }
    }
}

# ---------------------------------------------------------------- 6. VM only
if ($VM) {
    '6. VM: printing, audio, Bluetooth, file sharing, unused drivers'
    foreach ($s in 'Spooler', 'PrintNotify', 'PrintWorkflowUserSvc', 'PrintDeviceConfigurationService', 'PrintScanBrokerService', 'Audiosrv', 'AudioEndpointBuilder',
                   'bthserv', 'BTAGService', 'BthAvctpSvc', 'BluetoothUserService', 'LanmanServer') { SetStart $s 'disabled' }
    $patterns = 'netwtw*', 'netwsw*', 'netwew*', 'netwlv*', 'netwns*', 'netwbw*', 'netrtwlan*', 'netbc*', 'qcwlan*', 'netathr*', 'athw*', 'rtwlanu*', 'netr28*', 'netr7364*',
                'bcmdhd*', 'bcmwdi*', 'mrvlpcie*', 'net8192*', 'netevbd*', 'netmlx*', 'mlx4*', 'cht4*', 'nett4*', 'netnvm*', 'netbvbd*', 'netl1c*', 'netk57*', 'netelx*',
                'b57nd*', 'rt640*', 'rtux*', 'rtucx*', 'rtcx21*', 'msux*', 'net1ic*', 'net2ic*', 'ipoib*', 'ntprint*', 'prn*', 'tsprint*',
                'bth*', '*bluetooth*', 'usbvideo*', 'sensors*', 'hidsensor*', 'mdm*'
    # never delete a driver package that a device uses; oemNN.inf has to be mapped back to its original name
    $map = @{}
    (pnputil /enum-drivers) -join "`n" -split '(?m)^\s*$' | ForEach-Object {
        if ($_ -match '(oem\d+\.inf)') { $o = $Matches[1].ToLower(); if (($_ -replace 'oem\d+\.inf', '') -match '(\S+\.inf)') { $map[$o] = $Matches[1].ToLower() } }
    }
    $used = @(Get-CimInstance Win32_PnPSignedDriver | Where-Object InfName | ForEach-Object { $i = $_.InfName.ToLower(); if ($map[$i]) { $map[$i] } else { $i } })
    if ($used.Count -lt 5) { '  skipped the drivers: could not read the list of drivers in use' } else {
        $n = 0; $mb = 0
        foreach ($d in Get-ChildItem 'C:\Windows\System32\DriverStore\FileRepository' -Directory) {
            $inf = ($d.Name -replace '\.inf_.*$', '.inf').ToLower()
            if ($used -contains $inf -or -not ($patterns | Where-Object { $inf -like $_ })) { continue }
            $n++; $mb += SizeMB $d.FullName
            if (-not $DryRun) { Nuke $d.FullName -Quiet }
        }
        "  driver packages $(if ($DryRun) { 'to delete' } else { 'deleted' }): $n ($mb MB)"
    }
}

# ---------------------------------------------------------------- 7. Store
if ($NoStore) {
    '7. Microsoft Store: not repaired; update platform removed'
    foreach ($s in 'BITS', 'DoSvc', 'InstallService', 'camsvc') { SetStart $s 'disabled' }
    Nuke 'C:\Windows\UUS'
    if ($DisableFirewall) {
        SetStart 'mpssvc' 'disabled'
        SetStart 'BFE' 'disabled'                # never leave BFE on with mpssvc off: that blocks all inbound traffic, RDP and SSH too
    }
} else {
    '7. Microsoft Store: make app installation work'
    # nano11 keeps the Windows Update files but deletes the registration of two services that the Store needs.
    if (-not (Test-Path 'C:\Windows\UUS\amd64\wuauengcore.dll')) { '  WARNING: C:\Windows\UUS is missing. The Store will not be able to install apps.' }
    $wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    if (-not $DryRun) {
        foreach ($v in 'DoNotConnectToWindowsUpdateInternetLocations', 'DisableWindowsUpdateAccess', 'WUServer', 'WUStatusServer', 'UpdateServiceUrlAlternate') { Remove-ItemProperty $wu -Name $v }
        Remove-ItemProperty "$wu\AU" -Name 'UseWUServer'
    }
    SetReg "$wu\AU" 'NoAutoUpdate' 1             # no automatic Windows updates
    SetReg 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' 'AutoDownload' 2     # no automatic app updates
    foreach ($x in @('wuauserv', 'wuaueng.dll', 'WUServiceMain', 'Windows Update'), @('UsoSvc', 'usosvc.dll', '', 'Update Orchestrator Service')) {
        $name, $dll, $main, $title = $x; $k = "$Svc\$name"
        if ((Get-ItemProperty $k).ImagePath) { SetStart $name 'auto'; continue }
        if ($DryRun) { "  would create service $name"; continue }
        if (Test-Path $k) { Remove-Item $k -Recurse -Force }
        sc.exe create $name type= share start= auto error= normal binPath= 'C:\Windows\system32\svchost.exe -k netsvcs -p' depend= rpcss DisplayName= $title | Out-Null
        $rc = $LASTEXITCODE
        Set-ItemProperty $k ImagePath '%systemroot%\system32\svchost.exe -k netsvcs -p' -Type ExpandString
        New-Item "$k\Parameters" -Force | Out-Null
        Set-ItemProperty "$k\Parameters" ServiceDll "%systemroot%\system32\$dll" -Type ExpandString
        Set-ItemProperty "$k\Parameters" ServiceDllUnloadOnStop 1 -Type DWord
        if ($main) { Set-ItemProperty "$k\Parameters" ServiceMain $main }
        sc.exe sidtype $name unrestricted | Out-Null
        # let ordinary users start the service, as on a normal Windows
        sc.exe sdset $name 'D:(A;;CCLCSWRPLORC;;;AU)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;SY)' | Out-Null
        "  service $name created (sc.exe returned $rc)"
        $sh = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Svchost'; $g = (Get-ItemProperty $sh).netsvcs
        if ($g -notcontains $name) { Set-ItemProperty $sh netsvcs ([string[]]($g + $name)) -Type MultiString }
    }
    foreach ($s in 'BITS', 'DoSvc', 'InstallService', 'StorSvc') { SetStart $s 'demand' }
    SetStart 'camsvc' 'auto'                     # with camsvc off, downloads start and then hang without an error
}

# ---------------------------------------------------------------- 8. mitigations
if ($DisableMitigations) {
    '8. Spectre/Meltdown mitigations off'
    $mm = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    SetReg $mm 'FeatureSettingsOverride' 3
    SetReg $mm 'FeatureSettingsOverrideMask' 3
}

# ---------------------------------------------------------------- 9. cleanup task
'9. Cleanup task (at startup and at each sign-in)'
if ($DryRun) { "  would install $InstallDir\nano11-cleanup.ps1 and the task nano11-cleanup" } else {
    New-Item $InstallDir -ItemType Directory -Force | Out-Null
    Copy-Item "$PSScriptRoot\nano11-cleanup.ps1" $InstallDir -Force
    $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$InstallDir\nano11-cleanup.ps1`""
    Register-ScheduledTask -TaskName 'nano11-cleanup' -Force -User 'SYSTEM' -RunLevel Highest -Action $a -Trigger (New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn) | Out-Null
    "  task: $((Get-ScheduledTask -TaskName 'nano11-cleanup').State)"
}

# ---------------------------------------------------------------- 10. compression
if (-not $NoCompress) {
    '10. Compression (undo: compact /u /s:<folder> /a /i /q)'
    if ($DryRun) { '  would compress System32, SysWOW64 and SystemApps' } else {
        # XPRESS4K is what CompactOS uses, so the boot loader can read it. LZX is stronger but is only safe for files not needed at boot.
        foreach ($c in @('C:\Windows\System32', 'xpress4k'), @('C:\Windows\SysWOW64', 'lzx'), @('C:\Windows\SystemApps', 'lzx')) {
            $b = UsedMB; compact /c "/s:$($c[0])" /a /i /q "/exe:$($c[1])" | Out-Null
            "  {0,-24} {1,-9} freed {2} MB" -f $c[0], $c[1], [Math]::Max(0, $b - (UsedMB))
        }
        $b = UsedMB
        $skip = 'ntoskrnl.exe', 'ntkrnlpa.exe', 'ci.dll', 'bootvid.dll', 'pshed.dll', 'apisetschema.dll', 'KernelBase.dll', 'clfs.sys'
        $batch = New-Object System.Collections.Generic.List[string]; $len = 0
        $run = { if ($batch.Count) { cmd /c ('compact /c /a /i /f /q /exe:lzx ' + ($batch -join ' ')) | Out-Null; $batch.Clear() } }
        Get-ChildItem 'C:\Windows\System32' -Recurse -File -Force | Where-Object {
            $_.FullName -notmatch '\\(drivers|config|CodeIntegrity|DriverStore)\\' -and $_.Name -notmatch '^(hal|kd|kbd|api-ms-win|ext-ms-win|mcupdate_|winload|winresume)' -and
            $_.Extension -ne '.nls' -and $skip -notcontains $_.Name -and $_.Length -ge 8192 } | ForEach-Object {
            $batch.Add('"' + $_.FullName + '"'); $len += $_.FullName.Length + 3
            if ($len -gt 6000) { & $run; $len = 0 }
        }
        & $run
        "  {0,-24} {1,-9} freed {2} MB" -f 'C:\Windows\System32', 'lzx', [Math]::Max(0, $b - (UsedMB))
    }
}

# last, because removing apps needs it
SetStart 'WaaSMedicSvc' 'disabled'
SetStart 'TrustedInstaller' 'disabled'

if ($DryRun) { '== DRY RUN: nothing was changed.' }
else { $after = UsedMB; "== done: C: $before MB -> $after MB (-$($before - $after) MB). Reboot now, then check remote access$(if (-not $NoStore) { ' and install one app from the Store' })." }
