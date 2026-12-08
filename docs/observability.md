# A window into your machine

Hearth's operations interface is a read-only view of one dedicated VM. It combines
actual Linux and systemd observations with the machine declared in Git. It
does not reevaluate configuration because a browser requested a page, install
packages from HTTP, or offer mutation controls.

The collector and data model are Lisp. The browser uses local HTML, CSS and
JavaScript assets embedded in the saved executable. There is no CDN, hosted
monitoring account, remote telemetry, or additional metrics daemon. Netdata
inspired the live view; Hearth implements this focused subset itself.

## Measurements

One collector runs every five seconds, whether or not a browser is open. It reads:

| Observation | Source and meaning |
| --- | --- |
| CPU | Deltas of the first eight `/proc/stat` CPU counters; busy percentage of all cores. Idle includes I/O wait. Guest counters are already included in user/nice and are not counted twice. |
| Memory | `/proc/meminfo`: `MemTotal - MemAvailable`. Available cache is not presented as unavailable application memory. Swap is shown separately. |
| Network | `/proc/net/dev`: received/sent bytes per second across non-loopback interfaces. Bridges and their members can count the same traffic; inspect `:interfaces` in the raw counters when interpreting totals. |
| Disk I/O | `/proc/diskstats`: sectors converted to bytes per second across selected whole devices. Partitions, loop/RAM devices and mapper/RAID layers are excluded to avoid common double counting. |
| Load | The one-, five- and fifteen-minute averages in `/proc/loadavg`; these are scheduling load, not CPU percentages. |
| Uptime | `/proc/uptime`, since the last machine boot. |
| Filesystem space | `df` for `/` and Hearth's state directory, deduplicated by device. Updated every 30 seconds; actual available bytes may differ from total minus used because of reserved space. |
| Processes | `/proc/PID/stat`: process name, PID, resident memory and CPU deltas. One core equals 100%, so a multithreaded process can exceed 100%. The top 12 sort by CPU, then memory. RSS includes shared pages; do not sum rows to infer total memory. |
| Services | Batched `systemctl show`: actual state/substate, PID, user, working directory, cgroup memory, CPU time and restarts. New units enable CPU, memory and I/O accounting. Nginx is observed separately for public services. |

Process command lines and environments are not collected. PID/start-time pairs
prevent PID reuse from producing false CPU spikes. Counter resets and changes
in the network/device set create gaps rather than negative or invented rates.
The first rate observation is unknown until a second counter sample arrives.

One ring retains at most 720 metric samples, roughly one hour. History is kept
in memory and is lost when the collector restarts. Missing observations stay
missing; the UI does not fill them with zeros or connect long gaps. A collection
error retains the last good sample and displays the error and observation time.
Kernel timestamps and monotonic elapsed time have separate roles: rates use
monotonic time, while the UI labels observations with wall-clock time.

## Read-only configuration and state

Applications and Machine map the evaluated `hearth.lisp` into named fields,
commands, packages, routes, access entries and maintenance settings. This is
desired state, not a claim that every declaration has already been applied.
Application runtime fields come from systemd; unknown values are labeled as
unobserved, not as zero. A static site has no application process and shares
Nginx. Its release and web-server state are separate observations.

Changes shows desired and last applied revisions independently. During a new
build or after a failure, the prior active revision remains visible. The apply
journal and Git history persist across controller restarts; transient metrics
and process-lifetime counters do not. A quiet current plan is not a public HTTP
health probe or a comprehensive live firewall audit.

Logs reads or exports the last 1,000 entries from the selected application's
journal. Static sites use the shared Nginx journal. Reading logs is explicit;
resource observations continue through the server-push channel independently.

## HTTP transport

`GET /api/overview` returns the JSON observation, evaluated configuration map,
plan, revisions, recent commits, controller statistics and retained history.
`GET /events` sends an initial `snapshot` event, then `update` events after
collector observations. Reconnecting requests resynchronize history from the
server. Waiting clients block on a Lisp condition variable; they do not spin.
There is a limit of 16 simultaneous streams. Unknown routes share one request
statistics bucket so arbitrary URL paths cannot create unbounded counters.

The server accepts GET only, binds to `127.0.0.1`, rejects non-loopback Host
headers, and serves local assets under a restrictive Content Security Policy.
Use the existing SSH tunnel on port 7474. The REPL remains separately bound to
localhost on port 4005, with root authority in managed mode.

## The live Lisp image

The dashboard's sources are inspectable globals, not a separate monitoring
service hidden behind the interface:

| Variable / function | Contents |
| --- | --- |
| `hearth:*metrics-snapshot*` | Latest JSON-ready sample, cores, uptime, interfaces/devices, filesystems, processes and service observations. |
| `hearth:*metrics-history*` | Raw bounded ring. `hearth:metric-history-snapshot` returns an oldest-first copy while holding the metrics lock. |
| `hearth:*metric-counters*` | Latest raw CPU, memory, network, disk, load and uptime counters. |
| `hearth:*process-counters*` | CPU ticks keyed by PID/start time. |
| `hearth:*deployment-journal*` | Latest persistent apply journal observed by the collector. |
| `hearth:*metrics-error*` | Latest collection error, cleared on successful collection. |
| `hearth:*package-observation*` | Read-only cached APT candidates, holds, installed count, last transaction, observation time and collection error. |
| `hearth:*statistics*` | Keyword-keyed process-lifetime counters; `hearth:statistics-snapshot` returns a locked copy. |
| `hearth:*request-statistics*` | Per-route request count, errors, in-flight count, last status and last duration. |
| `hearth::*dashboard-runtime-previous*` | Previous systemd PID/CPU counters for per-service rates. |

Statistics include `:observations`, `:observation-errors`, `:http-requests`,
`:http-errors`, `:event-streams`, `:log-exports`, `:reconciliations`,
`:reconciliation-errors`, and `:last-reconciliation-seconds`. Reconciliation
counts include repeated checks of the same commit, not just deployments.

Use SLIME inspection, `describe`, and `trace` to explore these objects. For example:

```lisp
(gethash "sample" hearth:*metrics-snapshot*)
(gethash :observations (hearth:statistics-snapshot))
(gethash "/api/overview" hearth:*request-statistics*)
(hearth:metric-history-snapshot)
(trace hearth::read-metric-counters hearth::metric-sample)
```

The collector uses `hearth::*metrics-lock*`; statistics use
`hearth::*statistics-lock*`. Snapshot functions give safe entry points for
concurrent inspection. Live redefinitions retain `defvar` state. Changes made
through Swank still need saving to source and rebuilding to survive process
restart. This is a trusted administrator workshop, not a tenant boundary.

## Package observations

A separate worker reads the local APT cache once a minute with a time-bounded
`apt-get -s upgrade`. Simulation and disabled persistent package-cache paths
keep this observation read-only. It does not refresh indexes, download packages,
or take package-manager locks. The source indexes can be older than the
observation: the UI labels that distinction rather than claiming the system is
fully up to date. A failed observation retains the last good candidates with
an error. Resource graphs keep their own five-second collector.

APT operation timing and success/failure are recorded in the existing apply
journal. Last successful scheduled check and next eligible check are separate
from an index refresh or a completed package transaction. Next eligibility uses
the maintenance window plus the existing 24-hour cadence. Current APT history
provides transaction dates and package changes; its command line is omitted.
Holds, kept-back packages, and recorded reboot requests remain explicit.
