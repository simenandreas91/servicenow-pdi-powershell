# ServiceNow Helper Router

Resolve helper paths relative to `SKILL.md`.

Before guessing parameters, inspect the installed script:

```powershell
$script = Join-Path '<skill-root>' 'scripts/Get-ServiceNowTableShape.ps1'
Get-Command $script -Syntax
```

Most live-instance helpers accept `-Profile`, `-EnvPath`, and `-Instance`. Read `environment-routing.md` before selecting them. Discovery helpers commonly accept `-CachePath`, `-CacheTtlMinutes`, `-Refresh`, and `-NoCache`. Cache exploratory reads; use `-NoCache` after writes.

## CLI and private state

Run from PowerShell 7 at the skill root. Pass typed parameters inside `-Options` and keep `-Apply` at the top level. `-Compact` returns single-line JSON with status, elapsed milliseconds and data. `returned` means a payload was received. Inspect its evidence, state and completeness. A terminating error stops execution.

```powershell
$sn = './scripts/sn.ps1'
& $sn help
& $sn delivery -Syntax
$route = @{Profile='pdi_2'; EnvPath=(Resolve-Path './.env').Path}
& $sn inspect @route -Options @{Table='incident'; IncludeChoices=$true}
& $sn find @route -Options @{Text='priority'; Tables=@('sys_script','sys_script_include')}
& $sn impact -Options @{Table='incident'; Field='assignment_group'; IndexPath=$privateIndex}
& $sn diagnose @route -Options @{Mode='automation'; Key='incident'}
& $sn quality -Options @{Path='./assets/templates'}
```

Use a separate private index directory per principal, instance and scope. Discovery, capture, summary, scope inventory, shape, delta and index collections use `Invoke-ServiceNowToolkitTable -AllPages`. Most collection helpers allow 50 pages per table. Budget expiry, malformed links and duplicate IDs stop the read. Completeness describes the visible query only. Search bodies and ACL summaries bypass cache. `Confirm-ServiceNowUpdateCapture.ps1` takes expected names or application. Inspect `status`, `missing_names` and `duplicate_names`. A named subset check leaves unrelated captures for the full package audit.

`Manage-ServiceNowStory.ps1` keeps a private local record separate from time reporting. `Read` resolves one live story. `Start` creates a file once under local application data. `Record` appends sanitized evidence and `Status` rebuilds the matrix. Use the same source profile for the file and identify the actual environment on each event. Never copy secrets, raw records or screenshots into a manifest.

```powershell
$story = @{Number=$storyNumber; Profile=$sourceProfile}
& $sn story -Options ($story + @{Action='Start'; Criteria=@('Requester can submit','Unauthorized access denied')})
& $sn story -Options ($story + @{Action='Record'; Step='DevTest'; Environment='dev'; Criterion='Requester can submit'; Evidence=$testReference; Status='Passed'})
& $sn story -Options ($story + @{Action='Status'})
```

Also record scope, sets, artifacts, dependencies, preview/commit, target tests, rollback, handoff and cleanup where applicable. The manifest is a work record, never authorization or independent proof. `delivery` uses separate receipts per source completion and target promotion. See `update-set-promotion.md`.

Run `pwsh -NoProfile -File tests/Run.ps1 -Benchmark` with Node.js available. It checks routing, syntax, mocked transport, cache requests, safety invariants, discovery, delivery recovery, private story state, fixtures and JavaScript patterns. Timings use synthetic data.

## Capability Map

### Connection and exact execution

| Helper | Use | State |
| --- | --- | --- |
| `Resolve-ServiceNowConnection.ps1` | Dot-source shared profile/env resolution; fail closed on missing named targets | Local/read |
| `Invoke-ServiceNowTable.ps1` | Exact Table API GET/POST/PATCH/DELETE; UTF-8 body files, object/JSON output, bounded GET retries, explicit paging | Read or write by method |
| `Invoke-ServiceNowXploreScript.ps1` | Scoped server execution with structured output; preferred runtime probe | Depends on submitted script |
| `Invoke-ServiceNowBackgroundScript.ps1` | Background Script fallback when Xplore is unavailable or comparison is required | Depends on submitted script |

### Discovery, schema, and impact

| Helper | Use | State |
| --- | --- | --- |
| `Get-ServiceNowPdiHealth.ps1` | Build/user/scope/update-set/Xplore/Table API preflight | Read |
| `Get-ServiceNowScopeInventory.ps1` | Cached common-artifact inventory for one scope | Read |
| `Find-ServiceNowArtifact.ps1` | Targeted live search by name; optional body search | Read |
| `Get-ServiceNowTableShape.ps1` | Table metadata, dictionary, optional choices and ACL summary | Read |
| `Export-ServiceNowDelta.ps1` | Changed artifacts in one scope since a timestamp | Read/local file |
| `Build-ServiceNowInstanceIndex.ps1` | Reusable table/artifact index for broad discovery | Read/local files |
| `Find-ServiceNowIndexedArtifact.ps1` | Fast offline search of an existing index | Local/read |
| `Get-ServiceNowIndexedImpact.ps1` | Offline incoming/outgoing impact from index edges | Local/read |

### Update-set lifecycle

| Helper | Use | State |
| --- | --- | --- |
| `Set-ServiceNowUpdateSetContext.ps1` | Validate/select scoped update set; requires a new `-SnapshotPath` saved before any remote write | Controlled write |
| `Restore-ServiceNowPreferenceSnapshot.ps1` | Restore saved application/update-set preferences | Controlled write |
| `Confirm-ServiceNowUpdateCapture.ps1` | Check expected update XML names/application | Read |
| `Get-ServiceNowUpdateSetSummary.ps1` | Contents, types, scope mixing, and likely noise | Read |
| `Save-ServiceNowCustomerUpdate.ps1` | Force capture of one legitimate application file after diagnosing missed natural capture | Controlled write |
| `Export-ServiceNowUpdateSetXml.ps1` | Export one update set; `-Complete` also changes its state | Local file; conditional write |
| `Export-ServiceNowUpdateSetBatchXml.ps1` | Export a completed batch through the native hierarchy exporter and UI session; validate XML; optional remote-ID recovery | Creates temporary remote export records; local file |
| `Remove-ServiceNowArtifactWithDeleteCapture.ps1` | Snapshot, delete, and create deployable DELETE capture for one proven customer artifact | Destructive write |

The delete helper requires explicit deletion authority and target preview planning.

### Focused workflows

| Helper | Use | State |
| --- | --- | --- |
| `Test-ServiceNowNotification.ps1` | Inspect event/notification/email evidence; `-Trigger` queues an event | Read; conditional write |
| `Get-ServiceNowCompendiaSyncStatus.ps1` | Compact Compendia configuration/sync health | Read |
| `Initialize-ServiceNowAndrewReactApp.ps1` | Configure the maintained React/Vite boilerplate for a confirmed non-production instance; `-Install` installs dependencies | Local write; optional install |
| `Manage-VaarEnergiStoryMonitor.ps1` | Maintain local assigned-story approval/monitor state | Local state write |
| `Manage-VaarEnergiStoryWorkLog.ps1` | Maintain local Vår story work log/report state | Local state write |
| `Test-ServiceNowToolkit.ps1` | Offline regression checks with synthetic credentials and intercepted HTTP; run after changing core helpers | Local test |

Load the matching domain/customer reference for focused workflows.

## Command and response contracts

Use PowerShell 7. Prefer `& $helper @params` in the existing shell or `pwsh -NoProfile -File <path>`; avoid nested command strings. Table `-AsObject` returns native objects; default output is compact JSON with a `result` envelope. Use UTF-8 `-BodyPath` for substantial JSON and `-ScriptPath` or a single-quoted here-string for JavaScript. Python can process offline exports; share the existing credential resolver for instance calls.

### Table API

- `-TimeoutSec`: default 60; connection and stalled reads on PowerShell 7.4+.
- `-MaxRetries`: default 2; only GET HTTP 429/502/503/504. Retry-After up to 60 seconds is honored; longer waits fail. No automatic replay of writes, transport failures, or permanent errors.
- HTTPS origin required; redirects refused. These contracts are specific to the Table helper, not Xplore/Background Script.
- Collection GET: `-Offset`, `-Limit`, `-IncludePaginationInfo`. `pagination.next_offset` comes from the Link header; null means no next link supplied. Keep query/order/page size fixed and impose a budget. ACL-filtered short/empty pages can have a next link. Changing data prevents offset traversal from being a consistent snapshot.

Sources: [PowerShell HTTP behavior](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/invoke-restmethod), [ServiceNow pagination](https://www.servicenow.com/docs/r/api-reference/rest-api-explorer/c_RESTAPI.html).

### Xplore fidelity and impersonation

- An Xplore response with `status=finished` can still contain a thrown script error. Inspect the result type/value and error output, require the expected structured success result, and verify persisted state after writes. A wrapper that checks only `finished` can report a failed script as successful.

- Pass `-NoFixGsLog` when scripts contain source code as data, including embedded expected JSON, payload comparisons and code hashes. Xplore's log rewriting can alter a `gs.error(...)` string inside that data and manufacture a source mismatch. Compare the original values before diagnosing an import failure.
- After server-side impersonation, use `gs.getUser().hasRole(...)` for the current persona's role checks. In a multi-persona probe, `gs.hasRole(...)` returned stale results while the current user object and inherited role records agreed. Verify effective access through `GlideRecordSecure` or the relevant user-criteria API, and restore the original identity in `finally`.

### Cache and recovery

Discovery cache keys include resolved instance, username, and response shape. `-Refresh` replaces a cached entry; `-NoCache` bypasses caching for sensitive reads, permission changes, and post-write proof. Cached admin results cannot prove another persona's access.

`Set-ServiceNowUpdateSetContext.ps1` requires a new snapshot filename with a writable parent directory. It validates resumed sets as in-progress, non-Default, and scope-matching before writes. Keep the immutable snapshot and its `.applied.jsonl` sidecar together. Restore checks origin, principal, preference ID and last verified value, then re-reads changes. A conflict returns exit 2 and leaves that preference untouched. Manually reconcile legacy snapshots or unconfirmed writes without a journal. Concurrent changes between compare and write remain possible. `Save-ServiceNowCustomerUpdate.ps1 -UpdateSetSysId` asserts the capture destination; correct context and recapture on mismatch.
