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

## 0.3 Keeping an MCP server out of one project or worktree

Environment: Windows 11, Claude Code CLI 2.1.310, Codex CLI 0.159.3, Gemini CLI 0.57.0. Each case
ran in a throwaway git repository (and a `git worktree` of it) under the spike's own folder, which
sits below the user's home folder. No user-level config file was edited. Claude Code and Codex
read the real user config, which held a container-backed stdio server (`docker run --rm -i`), a
user-scope HTTP server, and plugins that bring their own servers. In Claude Code the container
server was denied in every run (see a), so no listing started its container. Runs: 4
`claude mcp list`, 4 `claude mcp get` (two servers, twice each), 1 `claude -p`.
The running containers of that image were compared before the first run and after runs 1, 2 and 4
and the `get` calls (run 3 and the `claude -p` call were not checked). One new container appeared during run 4: its `docker` client was a child of
a desktop-app session that started meanwhile, not of the spike's run. Codex's project-config
cases used a throwaway `CODEX_HOME` holding only a copy of `config.toml` (no auth files). Gemini
ran against a throwaway home (`GEMINI_CLI_HOME`) with two stdio servers in its user settings and
one in a local extension; no credentials were copied, so no Gemini session ran. Date: 2026-12-05.

Claude Code CLI. Docs: [MCP scopes](https://code.claude.com/docs/en/mcp#mcp-installation-scopes),
[settings files](https://code.claude.com/docs/en/settings#settings-files-and-who-they-affect),
[settings reference](https://code.claude.com/docs/en/settings-reference).

| # | Question | Run | Seen | Decides |
|---|---|---|---|---|
| a | Can project settings block a user-scope server? | [`deniedMcpServers`](https://code.claude.com/docs/en/settings-reference#deniedmcpservers) in the repo's `.claude/settings.local.json`, by `serverName` (the container server, the HTTP server) | both gone from `claude mcp list`; `claude mcp get` on the HTTP server says no such server; no container of the spike's | yes. The key is allowed in any file, lists from every file merge, and it matches by `serverName`, `serverCommand` or `serverUrl` "wherever it's defined". It blocks one user-scope server per project without touching `~/.claude.json`; the alternatives below the table do not fit as well |
| b | Can it block a plugin-provided server? | the same key with `serverUrl` matching one plugin's server | that server gone (that plugin has only this one server) | yes. Whether a block on one server of a plugin with several leaves the others loaded was not shown |
| c | Can a project turn a whole plugin off? | [`enabledPlugins`](https://code.claude.com/docs/en/settings-reference#enabledplugins) `{"<plugin>@<marketplace>": false}` in `.claude/settings.local.json`, and separately in the shared `.claude/settings.json` | the plugin's servers gone in both cases, in an untrusted folder too (the shared-file case used a one-server plugin) | yes. Project and local settings rank above user settings for this key |
| d | Can a project reject a `.mcp.json` server? | [`disabledMcpjsonServers`](https://code.claude.com/docs/en/settings-reference#disabledmcpjsonservers) | hidden from `claude mcp list`; `claude mcp get` shows `✘ Rejected` | yes, from any settings file, and it beats every approval |
| e | Does a `.mcp.json` above the repository count? | a `.mcp.json` in the home folder, none in the repo | listed as a project server, `⏸ Pending approval`, in each throwaway folder | undocumented, observed: a parent folder's `.mcp.json` reaches every repository below it, so a home-folder `.mcp.json` acts like a user-scope server that waits for approval in an interactive session. `claude -p` and SDK sessions load project servers [without asking](https://code.claude.com/docs/en/mcp#project-scope), so there it starts. `disabledMcpjsonServers` keeps it out per project (d) |
| f | Does an untracked local file approve `.mcp.json` servers? | `enabledMcpjsonServers` in an untracked `.claude/settings.local.json`, folder never trusted | still `⏸ Pending approval`, not started | as [documented](https://code.claude.com/docs/en/mcp#project-server-approvals-and-workspace-trust): approvals from the local file wait for the trust dialog; blocks (a, c, d) do not. Pending holds only for interactive sessions and the list: `claude -p` starts the server anyway (see e) |
| g | Does a worktree see the main checkout's local file? | the blocks of a–d in the main checkout's `.claude/settings.local.json`, then `claude mcp list` in a `git worktree` | every server blocked only by the main checkout's local file is back in the worktree (the container server stayed out through the worktree's own local file, and the plugin turned off in the worktree's shared `.claude/settings.json` stayed out) | on Windows the local file stays with each worktree, as [documented](https://code.claude.com/docs/en/settings#where-claude-code-keeps-the-local-file-in-a-git-repository) (elsewhere it is read from the main checkout's root). Each worktree needs its own `.claude/settings.local.json`; it is untracked, so the worktree's creator must write it |
| h | Can a session drop every configured server? | `claude -p --strict-mcp-config --mcp-config <empty list>` (one call) | the init message lists no MCP servers and no MCP tools; plugins still load | yes, per session: [`--strict-mcp-config`](https://code.claude.com/docs/en/cli-reference#cli-flags) skips servers "configured in places such as `.mcp.json`, `~/.claude.json`, or a plugin"; seen here for all three. A hub that starts sessions itself can pass exactly the servers a project needs |

Not usable for a per-project scope without a global change: the `/mcp` toggle stores its
`disabledMcpServers` list per project inside `~/.claude.json`
([docs](https://code.claude.com/docs/en/mcp#disable-a-server-without-removing-it)), and
`allowedMcpServers` (also allowed in any file) would need every wanted server listed.

Claude Code desktop-app sessions. Not tested: the spike cannot start one. The docs say the
desktop app reads the same settings files as the CLI
([settings](https://code.claude.com/docs/en/settings)), so a–d should hold. Three documented
differences: a worktree session started from the desktop app reads project settings and
`.mcp.json` from the **main checkout's root**, not from the worktree
([worktrees](https://code.claude.com/docs/en/worktrees#what-worktrees-share-with-the-main-checkout)),
so g differs there; the app also loads servers from `claude_desktop_config.json` into its local
sessions ([desktop](https://code.claude.com/docs/en/desktop#mcp-servers-from-the-claude-desktop-chat-app));
and the claude.ai connectors it hands to a session are out of reach of every MCP setting
([connectors](https://code.claude.com/docs/en/mcp#how-connectors-reach-claude-code)). Observed in the process list: the app runs
its sessions through its own bundled copy of the Claude Code CLI, a different version from the
one on `PATH`.

Codex CLI. Docs: [config basics](https://learn.chatgpt.com/docs/config-file/config-basic#configuration-precedence),
[MCP](https://learn.chatgpt.com/docs/extend/mcp?surface=cli).

| # | Question | Run | Seen | Decides |
|---|---|---|---|---|
| i | Does `codex mcp list` start servers? | `codex mcp list --json` | prints the config and returns at once (`auth_status: unsupported`); it does not connect | safe to probe; it shows the `enabled` flag, not whether a server runs |
| j | Can a project file disable a user-scope server? | `.codex/config.toml` in the repo with only `[mcp_servers.<name>] enabled = false`, project trusted (in the throwaway `CODEX_HOME`) | `enabled: false`; the rest of the server's table still comes from the user config | yes: the project layer merges key by key over the user's table. The project layer loads only in a trusted project; trust is recorded in the user's `config.toml` (`[projects.'<path>'] trust_level`), so enabling the layer for a new project is a global change |
| k | The same file in an untrusted project | real user config, project not trusted | `enabled: true`, silently | as documented: untrusted projects skip `.codex/` layers |
| l | Does a worktree inherit the main checkout's trust? | the same file in a `git worktree` of the trusted repo | `enabled: false` | observed: trust follows the main checkout, so trusting a repository once covers its worktrees |
| m | Per invocation | `-c mcp_servers.<name>.enabled=false` | `enabled: false` | yes, for that run, with no file |
| n | Can a plugin-provided server be turned off? | `-c 'plugins."<plugin>".mcp_servers.<server>.enabled=false'`, and separately `-c 'plugins."<plugin>".enabled=false'` | `codex mcp list` still shows it enabled; in three `codex exec` calls (no override, each override) the model named that server every time (four `codex exec` calls in all, user-scope container servers off by `-c`; no container appeared across the last three) | not confirmed. The docs place this control in "user config" (`plugins.<plugin>.mcp_servers.<server>`); neither a `-c` override nor the list showed an effect. Whether a project `.codex/config.toml` can carry it is untested |

Gemini CLI. Docs: [MCP servers](https://geminicli.com/docs/tools/mcp-server/#global-mcp-settings-mcp),
[configuration](https://geminicli.com/docs/reference/configuration#mcp),
[trusted folders](https://geminicli.com/docs/cli/trusted-folders/),
[extensions](https://geminicli.com/docs/extensions/reference/#disable-an-extension). The docs
site says Gemini CLI has been succeeded by Antigravity CLI; these results are for 0.57.0.
`gemini mcp list` connects to each server, so it starts their processes.

| # | Question | Run | Seen | Decides |
|---|---|---|---|---|
| o | Untrusted folder | `gemini mcp list` in a folder never trusted, no trust settings | every server, user-level and extension, `Disabled`, with a warning that user-level servers are suppressed in untrusted folders | the documented effect of an untrusted folder. The docs say folder trust is off by default; here it was on with no setting (observed) |
| p | Can workspace settings exclude a user-level server? | `.gemini/settings.json` in the repo with `"mcp": {"excluded": ["<name>"]}`, folder trusted (`GEMINI_CLI_TRUST_WORKSPACE=true`) | that server `Blocked`; the others are tried (shown `Disconnected`, since the test servers exit at once) | yes, per workspace, with no global change |
| q | And an extension's server? | the same key naming the extension's server | `Blocked` | yes, by server name |
| r | An allowlist | `"mcp": {"allowed": ["<name>"]}` | every other server `Blocked`, the extension's too | works; the strict form for a gate |
| s | Can a whole extension be disabled for one workspace? | `gemini extensions disable --scope workspace <ext>` | reported success; the state went into the **home's** `extensions/extension-enablement.json` as a path override; `gemini mcp list` still showed the extension's server | not confirmed: the list does not show the effect, and no session could run without credentials. It also writes a user-level file, so it is a global change |
| t | `gemini mcp disable <name>` | on a server from the user settings | `Server '<name>' not found` | not usable here (observed); the docs keep its state in a user-level file anyway |

Per session, `gemini --allowed-mcp-server-names` and `-e/--extensions` (from `gemini --help`;
neither found in the docs pages above) restrict servers and extensions; not tested, since they
need a session.

For the hub: `claude -p` sessions start `.mcp.json` servers without approval, so a project that
must not run one needs a block, not a missing approval. Each client has a per-project block that needs no global change: Claude Code
`deniedMcpServers` / `enabledPlugins: false` / `disabledMcpjsonServers` in the project's
`.claude/settings.local.json` (one per worktree on Windows), Gemini `mcp.excluded` or
`mcp.allowed` in the workspace's `.gemini/settings.json`. Codex has one too, but only in a
trusted project, and trusting is a write to the user config. For sessions the hub starts itself,
the per-session flags (`--strict-mcp-config` with `--mcp-config`, Codex `-c …enabled=false`)
avoid files altogether.

Not tested yet:
- Any desktop-app session, including a desktop worktree session reading the main checkout's
  settings.
- Claude Code `deniedMcpServers` in the shared `.claude/settings.json` (only the local file was
  tried for it) and by `serverCommand`; a `serverUrl` block on one server of a plugin with several.
- A Codex plugin server disabled from a project `.codex/config.toml`, and with a real session that
  shows which servers start.
- Gemini sessions: workspace-scoped extension disable, `--allowed-mcp-server-names`, and whether
  `mcp.excluded` behaves in a session as `gemini mcp list` shows.

## 0.2 Does the emulator use the GPU headless with `-gpu auto`?

**Not observed.** No emulator was seen at any check during the observation window (spot checks of
the process list, not a continuous watch), so there is no measurement yet. This section records
the method, what the machine's emulator configuration says, and what waits.

Environment: Windows 11, one discrete GPU, Android emulator 37.3.10 with three AVDs for x86_64
system images (`abi.type` in each `config.ini`). The spike was read-only: it never started,
stopped or reconfigured an emulator, an AVD or the device-bridge server, and it never ran `adb` or
`emulator` (the first `adb` call can start the shared server, see 0.1). Window: the process list
was checked repeatedly, at irregular intervals that were not recorded, from 07:18Z to about 08:22Z on
2026-12-05. The 0.6 sampler cannot fill the window afterwards: its records hold no process names
and no GPU counters. Date: 2026-12-05.

| # | Question | Run | Seen | Decides |
|---|---|---|---|---|
| a | Did an emulator run in the window? | process list by name (read-only): the names `emulator` and `qemu-system-x86_64.exe` from 07:18Z to 08:19Z (the tool was not recorded, so whether `emulator` also matched `emulator.exe` is unknown); any name containing `emulator` or `qemu` once, at 08:20Z; the exact name `qemu-system-x86_64.exe` alone at about 08:22Z | none at any check. Only the 08:20Z check would also have matched the headless binary `qemu-system-x86_64-headless.exe` (see below); whether `emulator.exe` stays up as its parent was not seen | nothing to sample; 0.2 stays open. A gate that ran between two checks, or a headless one before 08:20Z, could have been missed: before 08:20Z only `qemu-system-x86_64.exe` is certainly covered |
| b | Does the method read per-process GPU use? | `hub sample --gpu --processes` under a temporary `LIPOK_HOME` once, then `hub sample --gpu` four times, no emulator; fields read from the JSON line each run appends | each sample has `gpu.engines` (utilisation % per engine type: `3D`, `Copy`, `VideoDecode`, `VideoEncode` and others), total `dedicated` and `shared` bytes, and `by_util` / `by_dedicated` rows of `pid`, `name`, `util`, `engines`, `dedicated`, `shared`. Idle desktop: `3D` 0.0–0.4 %, about 2.1 GiB dedicated, the desktop compositor the largest holder in the sample read | the method works on this machine. It reads the Windows counter sets `GPU Engine` (`Utilization Percentage`) and `GPU Process Memory` (`Dedicated Usage`, `Shared Usage`) through PDH, over 0.5 s per sample |
| c | Which GPU mode do the AVDs ask for? | `hw.gpu.enabled` and `hw.gpu.mode` in every AVD's `config.ini` (read-only) | all three: `hw.gpu.enabled=yes`, `hw.gpu.mode=auto` | without a `-gpu` flag the emulator chooses the mode itself |
| d | Do the recorded launches override it? | each AVD's `emu-launch-params.txt`, the command line of its last launch (read-only) | no `-gpu` flag in any of the three. The newest (2026-12-04) is headless; its flags include `-no-window`, `-no-snapshot-load` and `-read-only` | the recorded headless launch requested the AVD's `auto` (no override in its flags) |
| e | Does a file on disk show what `auto` resolved to? | the runtime `hardware-qemu.ini` files in the AVD folders (read-only) | one AVD has one, from an April launch, with `hw.gpu.mode = host`; its mtime predates that AVD's last recorded launch (November), so that launch likely did not rewrite it, and the other two have none | no. The flags of that launch are unknown, so it does not show what `auto` resolves to |

What the measurement needs when an emulator gate runs: several `hub sample --gpu --processes`
over a minute or two, the rows for the emulator's processes (`emulator.exe` and the `qemu-system-*`
process it starts: the emulator folder ships `qemu-system-x86_64.exe` and
`qemu-system-x86_64-headless.exe`, so a headless gate may run under the second name; which one
runs was not seen), and the emulator's command line from the process list
(`Win32_Process.CommandLine`), all read-only. A watch by image name has to cover both names.
Expected, not yet seen: rendering on the host GPU shows `3D` utilisation and dedicated memory on
the `qemu-system` row; software rendering shows neither, with the load on the CPU instead.

Not tested yet:
- The measurement itself: GPU use of a headless emulator gate with `-gpu auto`.
- The flag comparison: `-gpu auto`, `-gpu host` and `-gpu swiftshader_indirect`, headless. It
  starts emulators, so it waits for an idle machine and the user's OK.

## 0.6 Idle load, peak commit, disk use over a week

Open. Results go here. (0.4 is answered in [plan.md](plan.md): the duplicated container server is
stdio-only and cannot be shared, so it is scoped instead, using 0.3.)
