# Resource Hub — spike results

Phase 0 answers. Each one gives the question, what was run, what was seen, and what it decides.
The spikes touched only processes they started themselves.

## 0.1 Windows Job Objects

Environment: Windows 11, Python 3 `ctypes` and `_winapi`, run from Git Bash inside an agent tool
process. Date: 2026-12-04.

| # | Question | Run | Seen | Decides |
|---|---|---|---|---|
| a | Is the agent's own tool process already in a job? | `IsProcessInJob` on itself | no | the hub's job is normally top-level |
| b | Nested jobs: can a process that is in a `KILL_ON_JOB_CLOSE` job create its own job and put a child in it? | outer job → Python → inner job → bash with two background `sleep` | assignment succeeds; the inner tree (bash, bash, sleep, sleep) is in the inner job; closing the inner handle kills all four | nested jobs work (Windows 8+); the hub may run under another job |
| c | Assigning a process **after** it started | `Popen` a bash that forks `sleep &`, then `AssignProcessToJobObject` | only bash joins; the `sleep` forked before the assignment **escapes** and survives the job | the child must be created `CREATE_SUSPENDED`, assigned, then resumed. `subprocess.Popen` cannot do this; `_winapi.CreateProcess` (returns the thread handle) or `ctypes CreateProcessW` can |
| d | Breakaway when the job does **not** allow it | a child in the job calls `CreateProcess` with `CREATE_BREAKAWAY_FROM_JOB` | `PermissionError: Access is denied`: the grandchild is not created at all | without `BREAKAWAY_OK` nothing escapes, but a tool that *insists* on breakaway fails instead of running. The hub must report such a failure clearly |
| e | Breakaway when the job allows it (`BREAKAWAY_OK`) | the same child | the grandchild starts outside the job and **survives** the job's close | the hub never sets `BREAKAWAY_OK` or `SILENT_BREAKAWAY_OK` |
| f | A Gradle daemon started by a build in the job | `gradle help` on an empty project, its own `--gradle-user-home`, `org.gradle.jvmargs=-Xmx192m` | the client exits; the daemon (`java.exe`) **stays in the job**; closing the job kills it. Peak job commit **619 MB** with a 192 MB heap limit; 7 processes; 29.8 s CPU | a daemon a job starts is the job's, and it dies with it. A heap flag is far below the process tree's real commit |
| g | A daemon the job did **not** start | (by construction) | a build that connects to an already running compatible daemon runs its work in that daemon, outside the job | gates must not reuse foreign daemons. Use an isolated daemon (its own user home or incompatible JVM args) or `--no-daemon`, otherwise their cost is not counted and not cleaned up |
| h | `docker run` (attached and `-d`) inside the job | `docker run [--rm] [-d] … sleep 120` | only `docker.exe` (the client) is in the job; after the job closes the container is **still running** in both modes | the Job Object does not control containers. Containers need `--label lipok.job=<id>` and an explicit stop by label |
| i | A foreground process in WSL | `wsl.exe -d <distro> -- … sleep 120` | `wsl.exe`, `wslhost.exe`, `conhost.exe` are in the job; after the close the Linux process is gone | a plain foreground command dies with its `wsl.exe` |
| j | A daemonised process in WSL | `setsid nohup … &` inside `wsl.exe` | the Linux process **survives** the job's close | WSL jobs need their own cleanup inside the VM: a PID or process-group file and a kill on exit |

Not tested yet, and deliberately so:
- **A real emulator gate inside a job.** `adb` starts a *server* on first use. That server is
  shared by every lane and every emulator on the machine. If a gate's first `adb` call starts the
  server inside the gate's job, closing the job kills it and disconnects the other lanes. The test
  waits for a moment when no emulator gate runs. Until then the design assumes the `adb` server
  must be started **outside** any job, as a machine service.
- Accounting of working set per job. The job gives peak *commit* exactly. Peak working set needs
  sampling of the job's process list.

## 0.2–0.6

Open. Results go here.
