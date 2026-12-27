# nano11-trim

Makes an installed [nano11](https://github.com/ntdevlabs/nano11) (Windows 11) **virtual machine** smaller and quieter, and lets the **Microsoft Store install apps again**, which plain nano11 cannot do.

Two PowerShell scripts, no downloads, no Windows files included.

> **Take a VM snapshot first.** There is no undo. Use this only on lab or throwaway VMs, never on your main PC.

## Before and after

Same VM, same settings (Proxmox VE, 2 vCPUs, 3 GB RAM, Windows 11 25H2), idle, nobody signed in, 5 to 7 minutes after boot. Script run with `-VM`.

| | Before | After | Change |
|---|---|---|---|
| Disk used on C: | 6.17 GB | **3.81 GB** | -2.36 GB (-38%) |
| RAM in use | 1079 MB | **974 MB** | -105 MB (-10%) |
| Committed memory | 804 MB | **729 MB** | -75 MB (-9%) |
| Idle CPU, median (measured on the host, % of one core) | 2.3% | **2.2%** | about the same |
| Processes | 55 | 54 | |
| Running services | 51 | 49 | |
| Enabled scheduled tasks | 162 | **14** | -148 |
| Install an app from the Store | fails (`0x80070422`) | **works** | |

How to read these numbers:

- One VM, one run of the script. Expect different numbers on yours.
- "Before" is nano11 with Edge installed and a few small tweaks already applied, not a freshly installed nano11.
- Idle CPU barely changes. The gain is in what no longer starts: on the test VM, the `LanguageComponentsInstaller` task used a full core for about 20 minutes after each boot, and the script turns it off.
- Making the Store work costs some RAM and services, because Windows Update, the firewall and the delivery services must run.

## Usage

Put both `.ps1` files in one folder, open PowerShell **as administrator** there, then:

```powershell
# 1. See what it would do. Changes nothing.
powershell -NoProfile -ExecutionPolicy Bypass -File .\nano11-trim.ps1 -VM -DryRun

# 2. Take a snapshot of the VM, then run it.
powershell -NoProfile -ExecutionPolicy Bypass -File .\nano11-trim.ps1 -VM
```

It took 13 minutes on the test VM, mostly for compression. Reboot afterwards, then check your remote access and install one app from the Store.

| Switch | What it does |
|---|---|
| `-DryRun` | Only lists the changes. |
| `-VM` | Also turns off printing, audio, Bluetooth and SMB file sharing, and removes unused drivers (Wi-Fi, physical network cards, cameras, printers...). **Do not use it on a physical PC.** |
| `-NoStore` | Does not repair the Store. Removes the update files and leaves the update services off. |
| `-DisableFirewall` | Turns Windows Firewall off. Needs `-NoStore`. |
| `-DisableMitigations` | Turns off the Spectre/Meltdown mitigations. Never use it where untrusted code runs. |
| `-NoCompress` | Skips NTFS compression, the slowest step. |
| `-Yes` | Does not ask for confirmation. |
| `-Force` | Runs even if the system does not look like nano11. |

Only `-VM` (and `-VM -DryRun`) was tested from start to finish. **The final versions of `-NoStore`, `-DisableFirewall` and `-DisableMitigations` have not been tested.**

## What it removes

- **Apps:** Xbox components, widgets, Copilot/AI components, Snipping Tool, print dialogs, Narrator quick start and similar.
- **Security:** Microsoft Defender files and services, SmartScreen, the Security Center. **The VM has no antivirus afterwards.**
- **System files:** the old Internet Explorer/Edge engine (`mshtml.dll`, `edgehtml.dll`), PlayReady DRM, telemetry, system sounds, .NET native images. Programs that embed the old browser engine, and DRM-protected video, stop working.
- **Background work:** almost all Microsoft scheduled tasks, most event log channels and trace sessions. Error and crash logs stay.
- **Networking:** NetBIOS and network discovery. With `-VM`, also file sharing from the VM.

It then compresses the Windows folders and installs a small cleanup task in `C:\Program Files\nano11-trim`, which runs at startup and at each sign-in.

Automatic Windows Update installation is turned off. nano11 cannot be serviced normally anyway, so **the VM gets no security updates**. Keep it off untrusted networks.

## Why the Store fails on nano11, and the fix

The Store files are still there, but the services that app installation needs are missing or off. The script:

1. creates the `wuauserv` and `UsoSvc` services again;
2. sets `BITS`, `DoSvc`, `InstallService` and `StorSvc` to start when needed, and keeps the firewall service running;
3. turns on **`camsvc`** (Capability Access Manager). This is the easy one to miss: without it, downloads start and then hang.

If `C:\Windows\UUS` was already deleted from your image, the script cannot bring it back.

## Tested on

nano11 built from Windows 11 25H2 x64, on Proxmox VE. It is **not** tested on tiny11, regular Windows 11 or ARM64. The script stops if the system does not look like nano11.

## Credits and license

nano11 is made by [NTDEV](https://github.com/ntdevlabs). This project is not affiliated with NTDEV or Microsoft. You need your own Windows license.

MIT, see [LICENSE](LICENSE). No warranty.
