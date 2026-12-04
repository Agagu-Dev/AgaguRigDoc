RigDoc - PC health monitor
==========================

Records your PC's temperatures and performance in the background and tells you, in plain words,
when something is wrong and how to fix it. Windows 10/11. Free and open source (MIT License).

[Install]
1. Extract the whole ZIP first (do not run it from inside the ZIP)
2. Double-click "Install.bat"
   - If you see "Windows protected your PC": click "More info" -> "Run anyway"
   - When asked "Do you want to allow this app to make changes": click "Yes"
3. When you see "Setup complete!" you are done; a test notification appears in the corner
The language follows your Windows display language (Chinese or English). To force one, create
RigDoc\lang.txt containing en or zh.

[What you get]
- Desktop "RigDoc": opens a page in your browser with three tabs (it stays on your PC; nothing is uploaded by default, see Privacy):
  "Now" updates every 2 s and shows what Task Manager does not: a plain-words check-up
  ("All good" / "busy but slow: the hardware is throttling" / overheating / low memory),
  CPU / GPU / SSD temperatures compared with what is usual for this PC (7-day median),
  CPU performance (is it throttled?), the last 10 minutes as small charts, and the programs using
  the most CPU and memory next to what they usually use (amber = much more than usual).
  The page is served by a small local server that only accepts this PC (localhost, a one-time
  code in the address); it stops by itself about 3 minutes after you close the page.
  "History" has 24-hour / 7-day / 30-day charts of
  temperatures, CPU load and performance (throttled periods shaded red), GPU load and free memory,
  plus a "Programs" section: a program map (browsers / dev tools / communication... and each program,
  by CPU or memory), rankings, which programs use the CPU at which hours, who was running during
  overheating / throttling / low memory, and memory use over time of the biggest users (to spot leaks).
  "Devices" connects your own PCs (optional, off by default). Click "Create a group" on one PC to get a
  code (e.g. k7mq-x4pd-9rtw-h2fn) and enter it in the "Devices" tab of another PC: they can then see each
  other's history and compare temperatures, minutes throttled, memory and top programs side by side.
  When joining you can choose "Also let the group see this PC" (ticked by default); untick it to only view.
  Data is uploaded once a day at report time and downloaded when you open the page: not live, very
  little network use. You can leave the group at any time.
- Background logging: one record per minute in <your user folder>\RigDoc\logs
- Notifications with fixes: CPU / GPU / SSD overheating, CPU throttling, low memory
  (the same problem is reported at most once every 3 hours)
  - CPU / GPU limits are set automatically from the throttling temperatures your PC reports
    (95°C / 87°C when nothing is reported). Integrated GPUs share the CPU die and use the CPU limit.
  - Throttling: on AC power, the CPU is busy but runs below half its base clock, or the firmware
    reports it is slowing the CPU, for 5 minutes in total. This catches slowdowns even on PCs whose
    temperature readings are inaccurate.
- Who is using it: the top 3 CPU and memory users are logged every minute (processes with the same
  name are combined, e.g. all chrome tabs). Notifications say "Top CPU users at the time: chrome 35%...";
  hover over the CPU or memory chart in the history page to see who it was at that minute; the "Now"
  tab lists the current top 8. Usage of all programs is also summarized every hour
  (logs\apps-YYYY-MM.csv), so background programs below 3rd place show up too; only programs with
  noticeable usage are kept, about 1-2 MB per month.
- Scheduled report: by default at 22:00 covering the previous 24 hours, written to logs\daily-report.txt;
  notifies only when something is wrong (written at the next start-up if the PC was off). To change the time,
  get two a day (e.g. 10:00, 22:00, 12 hours each) or a notification for every report, edit RigDoc\settings.txt
- In standby a record is taken every 10 minutes, so overheating in a bag is still reported (at the first check after waking)
- Update notice: checks GitHub once a day and notifies you of a new version (never downloads or installs anything)
- Records older than 6 months are deleted automatically

[Resources]
Almost none: a small script runs for 2-5 seconds once a minute; about 3 MB of records per month.

[Limitations]
- CPU temperature comes from the Windows thermal zone (measured by the motherboard near the CPU),
  not the core sensor, so it may differ from HWiNFO by a few degrees; some PCs do not provide it.
  When in doubt, trust the throttling notice: whether the PC slows down matters more than the exact number.
- NVIDIA GPUs report their own temperature; integrated GPUs show the chip temperature.
- An NVIDIA GPU is only read when the PC is on AC power and the GPU is already awake: reading a
  sleeping GPU wakes it up and wastes power. On battery or while it sleeps, the GPU columns are left
  blank and the "Now" tab shows "sleeping". This is intentional, not a fault.
- With several drives, the SSD temperature is the hottest drive at that moment.

[Optional: precise temperature module]
Setup asks whether to add it (default: no). With it, RigDoc reads the real CPU core temperature,
judges CPU overheating by the distance to the throttling point (TjMax), and the "Now" and
"History" tabs get a "CPU core (precise)" reading.
- It downloads LibreHardwareMonitor (~6.5 MB, open source) from GitHub and installs the PawnIO kernel
  driver (Microsoft-signed, ~3.3 MB). File hashes are verified before anything is installed. A few
  antivirus tools may warn about the driver.
- Add it later / check it / remove it (in PowerShell):
    powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\RigDoc\precise-temp.ps1" -Install
    powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\RigDoc\precise-temp.ps1" -Status
    powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\RigDoc\precise-temp.ps1" -Uninstall -RemoveDriver
  (-RemoveDriver also removes the PawnIO driver; leave it out if other software such as FanControl uses it)

[Privacy]
- Nothing is uploaded by default: all records stay on this PC in <your user folder>\RigDoc\logs.
- Only after you create or join a group in the "Devices" tab is this PC's last 30 days of records (the same
  data as the History tab) uploaded, once a day. It is encrypted with the code first (AES-256 + HMAC
  signature) and stored on a relay (a small service the author runs on Cloudflare) for the group's PCs to
  download. The relay does not have the code, so it can neither read nor alter the data; the code is kept
  only on your PCs (encrypted with your Windows account). The code is the key: only give it to your own PCs.
  Leaving the group or uninstalling deletes this PC's data from the relay; it is also deleted after 90 days
  without updates. To use your own relay, put sync-url.txt with its address in the RigDoc folder
  (source code: cloud\rigdoc-sync on GitHub).
- Apart from the device group, the only network access is reading the version file (VERSION) on GitHub once a day; no data
  about your PC is sent. To turn it off, open RigDoc\alert-check.ps1 in Notepad and change
  $UPDATE_CHECK = $true to $false. (Adding the precise module downloads its files from GitHub once; nothing is uploaded.)
- The page opened by the desktop shortcut is served by a small local server that only listens on
  localhost (other computers cannot connect); the address carries a one-time code and the origin is
  checked, so other websites cannot read it. It stops by itself about 3 minutes after you close the page.
- Recorded: temperatures, load, free memory, power state, hardware model names, and the names of the
  top 3 CPU and memory users each minute and of each program's hourly usage (e.g. chrome, Teams). Not recorded: window titles, your files,
  websites or accounts. Before sending your records to someone, note they will see which programs you used.

[Uninstall]
Double-click "Uninstall.bat" -> click "Yes". Records are kept; delete the RigDoc folder if you do not need them.
If you are in a device group, it leaves the group and deletes this PC's data from the relay.
If the precise module is installed, you are asked whether to remove the PawnIO driver too.

[Using it with Claude Code]
If Claude Code is installed, setup also adds the skill "rigdoc" (in <your user folder>\.claude\skills\rigdoc).
Ask Claude "why is my PC slow" or "is my CPU too hot" and it will check RigDoc's records first.

License: MIT (see LICENSE). Source: https://github.com/Agagu-Dev/AgaguRigDoc
