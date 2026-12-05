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

## 0.5 Gradle and Kotlin daemon idle timeouts from outside the project

Environment: Windows 11, JDK 24, Gradle 8.14.3 run straight from a wrapper distribution already on
disk, from Git Bash through the POSIX start script `bin/gradle` (`gradle.bat` not run), Kotlin
Gradle plugin 2.2.21. Each case is a throwaway project with its own
`--gradle-user-home`, so no other Gradle daemon could be reused. The plugin and compiler were downloaded
from the Gradle Plugin Portal and Maven Central into one primed user home, and its
`caches/modules-2` was copied into each case's home. 2.2.21 was not in the machine's shared cache,
so the Kotlin daemon's compiler classpath could not match another daemon's. The spike recorded the
daemon PIDs it started: the Gradle daemon from the `daemon-<pid>.out.log` name in its user home, the
Kotlin daemon as the child of that PID. It polled every second whether they still ran. Exit time
counts from the moment the client returned. Date: 2026-12-05.

Gradle daemon: `org.gradle.daemon.idletimeout=20000` (milliseconds), through one channel per case.

| # | Question | Run | Seen | Decides |
|---|---|---|---|---|
| a | Does the documented property work in the project? | `gradle.properties` in the project folder (control) | exits 25 s after the build; the log says "Daemon will be stopped at the end of the build after being idle" | the property and its unit are as documented: [`org.gradle.daemon.idletimeout`](https://docs.gradle.org/current/userguide/build_environment.html#gradle_properties_reference), milliseconds, default 10800000 (3 h) |
| b | Does the user home's `gradle.properties` set it? | `gradle.properties` in the user home | exits 27 s after | works from outside the project. The docs put the user home's value above the project's ([precedence](https://docs.gradle.org/current/userguide/build_environment.html#sec:gradle_configuration_properties)); for this property not tested here, for `org.gradle.jvmargs` see k |
| c | Does `-D` on the command line set it? | `-Dorg.gradle.daemon.idletimeout=20000` | exits 25 s after | works from outside the project |
| d | Does an environment variable set it? | `GRADLE_OPTS=-D…`, and separately `JAVA_OPTS=-D…` | exit 22 s and 26 s after | both work. The start script hands `JAVA_OPTS` and `GRADLE_OPTS` to the client JVM only, so it is the client that takes the property when it starts the daemon. The [docs](https://docs.gradle.org/current/userguide/build_environment.html#environment_variables_reference) say `GRADLE_OPTS` "typically doesn't affect the daemon"; this property is an exception |
| e | Does `-P` set it? | `-Porg.gradle.daemon.idletimeout=20000` | alive after 120 s | `-P` does not set it |
| f | Does an init script set it? | `init.d/*.gradle` in the user home with `System.setProperty("org.gradle.daemon.idletimeout", "20000")` | alive after 120 s | no effect: the init script runs inside the daemon, which (g) does not take the timeout from its own system properties |
| g | Do the daemon's own JVM arguments set it? | `org.gradle.jvmargs=… -Dorg.gradle.daemon.idletimeout=20000` | alive after 120 s | the daemon does not read it from its own system properties |

Kotlin daemon: `autoshutdownIdleSeconds=30` inside the system property `kotlin.daemon.options`
(`runFilesPath=<case folder>,autoshutdownIdleSeconds=30`), with the Gradle daemon kept up for
10 minutes. Neither the system property nor the option is in the
[Kotlin docs](https://kotlinlang.org/docs/gradle-compilation-and-caches.html#the-kotlin-daemon-and-how-to-use-it-with-gradle).
Both names come from the plugin's own classes. The Kotlin daemon's log confirms each run that
worked: `daemon args: … --daemon-autoshutdownIdleSeconds=30`, then "Idle timeout exceeded 30s".

| # | Question | Run | Seen | Decides |
|---|---|---|---|---|
| h | Without a timeout | only `runFilesPath` set | alive after 150 s while the Gradle daemon runs | no short default; consistent with the documented two idle hours (not measured) |
| i | When the Gradle daemon exits | Gradle idle timeout 20 s, no Kotlin timeout | the Kotlin daemon exits 25–28 s after the build; its log says "No more clients left" | as [documented](https://kotlinlang.org/docs/gradle-compilation-and-caches.html#the-kotlin-daemon-and-how-to-use-it-with-gradle), it stops with its Gradle daemon. A short Gradle timeout is enough for both |
| j | Does the project's `gradle.properties` set it? | `org.gradle.jvmargs=… -Dkotlin.daemon.options=…` in the project's `gradle.properties` (control) | exits 33 s after | works |
| k | Does the user home's `org.gradle.jvmargs` set it? | the same `org.gradle.jvmargs` line in the user home | exits 33 s after | works, but it **replaces** the project's whole `org.gradle.jvmargs`. A case with `org.gradle.jvmargs` in both files ran with the user home's and ignored the project's Kotlin options. Even an empty `org.gradle.jvmargs=` line in the user home replaced it |
| l | Does a `systemProp.` line in the user home set it? | `systemProp.kotlin.daemon.options=…` in the user home | exits 34 s after | works and leaves the project's JVM arguments alone |
| m | Does `-D` on the command line set it? | `-Dkotlin.daemon.options=…` | exits 32–33 s after | works |
| n | Does `GRADLE_OPTS` set it? | `GRADLE_OPTS=-Dkotlin.daemon.options=…` | exits 32–33 s after | works |
| o | Does an init script set it? | `System.setProperty('kotlin.daemon.options', …)` in the user home's `init.d` | exits 32–33 s after | works, likely because the plugin reads the property at compile time, after init scripts have run |
| p | Does a Gradle property of the same name set it? | `kotlin.daemon.options=…` in the user home | alive after 150 s; the run file is in the default folder | not read as a Gradle property |
| q | Do the Kotlin daemon's JVM arguments set it? | `kotlin.daemon.jvmargs=-Dkotlin.daemon.options=…` in the user home | alive after 150 s | not read there. The plugin passes the options to the daemon as `--daemon-…` command-line arguments (its log shows them), so a system property inside the daemon JVM does not count |
| r | Where the Kotlin daemon registers | the run files, with and without `runFilesPath` | without it, the run file goes to the shared folder under the user's local app data, next to other projects' daemons. With it, the run file goes to the given folder. The daemon log and the Kotlin client's (the Gradle daemon's) `.alive` marker go to the temp folder either way | a gate should set `runFilesPath` per job, so its build cannot find and use a Kotlin daemon from outside the job (the isolation itself was not tested) |
| s | What a forced kill leaves behind | the spike's own daemons killed by PID at the end of each case: every Gradle daemon still up (15 runs, successful ones included), and the Kotlin daemon in the 6 runs where it did not exit | the `.run` file stays in the run folder, and the Kotlin client's (the Gradle daemon's) `.alive` marker stays in temp. When the Gradle daemon exits idle, neither is left | after a forced cleanup, the hub deletes the job's own run folder. The markers sit in the shared temp folder, so the hub can only remove those its own daemons name (in their logs); leftovers of others are not reaped |

The idle exits came 2–7 s after the Gradle timeout and 2–4 s after the Kotlin timeout (whole-second clock, polled every second, so about ±2 s). Gradle
logs idle time in whole minutes ("idle for 0 minutes").

For the hub, all of this works from outside the project with no project file changed: a gate's own
user home gets `org.gradle.daemon.idletimeout` and `systemProp.kotlin.daemon.options` (timeout plus
a per-job `runFilesPath`) in its `gradle.properties`. On a shared user home the same values go on
the command line as `-D`. This holds only for a daemon the build starts fresh: whether a reused
daemon picks up the new timeout is untested (see below).

Not tested yet:
- Gradle 9.x and other Kotlin plugin versions. The Gradle names are in the current docs; the Kotlin
  names come from 2.2.21's classes and may change.
- Whether a running daemon that is reused takes a new idle timeout from the next build's `-D`.
  Every case started a fresh daemon.
- `JAVA_OPTS` for the Kotlin daemon, and the documented `kotlin.daemon.jvm.options` (inside
  `org.gradle.jvmargs`) as a carrier for `autoshutdownIdleSeconds`.
- Which value wins when the project sets `systemProp.kotlin.daemon.options` and the command line
  sets `-Dkotlin.daemon.options` too. The documented order puts the command line first.
- Whether a Kotlin daemon exits by itself when its Gradle daemon is killed by force and the
  `.alive` marker stays. In a Job Object the Kotlin daemon, a child of the Gradle daemon, should be
  in the job too and die with it (0.1 f covered only Gradle).

## 0.2, 0.3, 0.6

Open. Results go here.
