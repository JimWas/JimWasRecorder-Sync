# JimWasRecorder Sync

Windows GUI app that automatically syncs **JimWasRecorder** video and audio recordings from a jailbroken iPhone (Dopamine, iOS 17) over SSH to a local folder.

Pure PowerShell 5.1 + WinForms, no extra installs: it uses the OpenSSH client that ships with Windows (`ssh.exe`, `scp.exe`, `ssh-keygen.exe`).

## Features

- **One-click sync** of `.mov .m4a .mp4 .caf .wav` files from the recorder folder on the phone (default `/var/mobile/Documents/JimWasRecorder`). Non-media files (`debug.log`, `location.plist`) and the `.inprogress` folder are never copied.
- **Skip already-copied files:** a file counts as already copied if a file with the same name **and size** exists in the destination folder or in any of the extra "Also skip if already in" folders (semicolon separated).
- **Safe transfers:** each file is downloaded to `name.part`, its size is checked against the phone's copy, then it is renamed. The original modified time is kept. A transfer stalled for 90 s is aborted and the partial file is removed.
- **Skip files still recording:** files modified in the last 60 s, or listed in `.inprogress`, are left for the next sync.
- **Delete from iPhone after verified copy** (optional, off by default; see [Safety](#safety)).
- **Auto-sync every N minutes**, minimize to the system tray, start minimized, and run at Windows login.
- **Test Connection** button, progress bar, per-file log pane, a status line with the last sync time, and a log file.
- **Handles the phone being offline:** a quick TCP check tells you "Phone offline" without errors or hanging. If the phone drops out mid-sync, that sync stops cleanly.
- **SSH key login** (one click), with an encrypted password fallback.
- The UI stays responsive because transfers run in a background runspace.

## Requirements

- Windows 10 or 11 with the built-in **OpenSSH Client** (Settings > Apps > Optional features > OpenSSH Client; installed by default on current Windows). Windows PowerShell 5.1 (built in).
- A jailbroken iPhone running an **OpenSSH server** (for example Dopamine rootless on iOS 17 with the `openssh` package) on the same network. Windows Mobile Hotspot works well; the phone is then usually at `192.168.137.x`.
- The phone has GNU `find`, `base64` and `sh` (standard on Dopamine/Procursus).

## Install

1. Copy the files to a folder, for example `C:\Users\<you>\JimWasRecorderSync\`:
   `JimWasRecorderSync.ps1`, `JWRCore.ps1`, `Launch.vbs`, `JimWasRecorderSync.cmd`
2. If you downloaded them as a ZIP, unblock them (PowerShell): `Get-ChildItem <folder> | Unblock-File`
3. Optional: create a Desktop shortcut with target
   `wscript.exe "C:\Users\<you>\JimWasRecorderSync\Launch.vbs"`

## Launch

- **GUI:** double-click `JimWasRecorderSync.cmd`, or use the shortcut to `Launch.vbs`, which opens the app without a console window. `Launch.vbs -Minimized` starts it in the tray.
- **Headless** (for Task Scheduler or scripts) uses the settings saved by the GUI:

  ```
  JimWasRecorderSync.cmd -SyncOnce         (alias: -NoGui)
  JimWasRecorderSync.cmd -TestConnection
  JimWasRecorderSync.cmd -SetupKey
  ```

  | Exit code | Meaning |
  |---|---|
  | 0 | OK |
  | 1 | Error (auth, missing folder, ...) |
  | 2 | Phone offline / unreachable |
  | 3 | Partial (some files failed) or cancelled |

## First-time setup

1. Enter the phone IP, port (22), user (`root`) and password, then click **Test Connection**.
2. Click **Set up key login**. This generates an ed25519 key on the PC and appends it to the phone's `authorized_keys`, then checks that key-only login works. From then on the password is only a fallback.
   - On **Dopamine (rootless)**, root's home directory is **`/var/jb/var/root`**, not `/var/root`. The key goes into `/var/jb/var/root/.ssh/authorized_keys`. The app uses `$HOME` on the phone, so it picks the right path automatically.
3. Pick the destination folder. Add any folder that already holds earlier copies to **Also skip if already in**.
4. Click **Sync Now**, or turn on **Auto-sync**.

## Settings and files

Everything is stored per user in `%APPDATA%\JimWasRecorderSync\`:

| File | Purpose |
|---|---|
| `settings.json` | All options. The password is stored only as a Windows **DPAPI**-encrypted string (readable only by your Windows account on that PC). |
| `id_ed25519`, `id_ed25519.pub` | SSH key used for key login |
| `known_hosts` | The phone's SSH host key, used by this app only |
| `askpass.cmd` | Helper that decrypts the DPAPI password in memory for ssh (contains no secret) |
| `sync.log` | Log of every sync (rotated at 5 MB) |

Never share or commit that folder.

## Safety

- **Delete from iPhone after verified copy** is **off by default** and asks for confirmation when you turn it on.
- Deletion only happens after a sync that finished without errors, and only for files with a local copy whose size equals the phone's size. On the phone, each delete is `find ./<file> -size <exact bytes>c -delete`, so a file whose size changed after verification is left alone.
- Files that are still recording are never copied or deleted.

## Troubleshooting

- **"Phone not reachable"**: turn on the Windows Mobile Hotspot (or Wi-Fi), unlock the phone and check the IP. The phone's IP can change after reconnecting.
- **"Host key changed" / "Host key verification failed"**: this is expected after re-jailbreaking or reinstalling OpenSSH. Remove the phone's line from `%APPDATA%\JimWasRecorderSync\known_hosts` (or delete the file), then click Test Connection again.
- **"Login refused"**: check the user and password, or run **Set up key login** again.
- **Slow first connect**: some jailbroken sshd setups take a few seconds to accept connections. The app waits up to 8 s to connect.
- Details for every run are in `%APPDATA%\JimWasRecorderSync\sync.log` (use the **Log file** button).

## Security recommendation

Jailbreaks ship with the well-known default root/mobile password **`alpine`**. Anyone on the same network can log in with it. Change it on the phone (`passwd` for both `root` and `mobile`), then enter the new password in the app. Key login keeps working after you change the password.

## License

MIT, see [LICENSE](LICENSE).
