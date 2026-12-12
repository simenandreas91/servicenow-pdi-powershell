# Discovery and diagnostics

These helpers use read-only Table API calls. They do not prove runtime behavior or bypass ACLs.

## Instance index

`Build-ServiceNowInstanceIndex.ps1` retains the seven-file JSON contract (`metadata`, `tables`, `fields`, `choices`, `artifacts`, `symbols`, `edges`).

```powershell
& scripts/Build-ServiceNowInstanceIndex.ps1 -Profile dev -EnvPath '<approved-env>' -Scope x_example -Artifacts -OutputPath .servicenow-index
& scripts/Build-ServiceNowInstanceIndex.ps1 -Profile dev -EnvPath '<approved-env>' -Scope x_example -Artifacts -Incremental -OutputPath .servicenow-index
```

`-TablesOnly` omits dictionary and artifacts. `-IncludeBodies` includes script and template fields. `-PageSize` defaults to 500, and `-MaxPagesPerTable` defaults to 1000. Pagination follows the server next link. `-Incremental` requires a prior complete artifact index for the same instance, principal, profile, scope, and body setting. It refreshes table, field, and choice metadata fully; artifact reads use the previous `generated_at` watermark with `-OverlapMinutes` (default 2). It merges by artifact table and sys_id and rebuilds symbols and edges. An artifact read failure aborts incremental refresh before replacing the existing index. Full artifact read failures set `completeness=partial` and list failures in `table_status`.

Incremental output has `completeness=stale_possible` and a `stale_reasons` entry because deleted artifacts and changes without an advanced `sys_updated_on` cannot be detected. Run a full build to clear that status. Offset pagination is not a transactional snapshot, and ACLs can hide records. Generated files can contain sensitive metadata and, with `-IncludeBodies`, source code; keep them local and out of Git.

## Change impact

```powershell
& scripts/Get-ServiceNowChangeImpact.ps1 -IndexPath .servicenow-index -Table sys_db_object -Key x_example_case
& scripts/Get-ServiceNowChangeImpact.ps1 -IndexPath .servicenow-index -Table sys_script -SysId '<32-character-id>'
```

For field impact use `-Table incident -Field assignment_group`. This combines table relationships with optional field-name matches when bodies were explicitly indexed. Candidate matches need live inspection. Index edges also include inheritance, catalog fulfillment and variable links, Workspace screen types and cross-scope targets when present. Use `recent_changes` for fresh change history. Run a full refresh after deletes, permission changes, scope moves or index format changes.

`-Table` narrows the identity. Pass `-SysId` or `-Key`; `-Limit` defaults to 100 and caps relationship and candidate output separately. `verified_index_relationships` are explicit edges in the snapshot, not live runtime proof. `candidates` are other artifacts on the same target table, not confirmed dependencies. The result carries index completeness and regression suggestions. Re-read exact records and test the runtime path before editing.

## Diagnostics

```powershell
& scripts/Get-ServiceNowDiagnostics.ps1 -Mode flow -RecordSysId '<32-character-id>' -SinceHours 24
& scripts/Get-ServiceNowDiagnostics.ps1 -Mode recent_changes -ScopeSysId '<32-character-id>' -SinceHours 48
& scripts/Get-ServiceNowDiagnostics.ps1 -Mode execution -RecordSysId '<32-character-id>'
```

Modes: `flow`, `history`, `email`, `integrations`, `workspace`, `automation`, `recent_changes`, `execution`. Pass a record sys_id or a narrow key; `recent_changes` also accepts a scope sys_id. `-SinceHours` defaults to 24, `-LimitPerTable` to 25, and `-MaxPagesPerTable` to 2. Each source reports query, status, rows, and truncation. Errors are isolated per table because some ServiceNow versions or ACLs lack a source. `execution` combines flow context, event, email, and log clues by the supplied anchor; timestamps and keys need manual correlation. These queries are diagnostic hints, and exact field names or retention can differ by instance. No credentials or message bodies are included by default.
