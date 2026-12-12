# Testing utilities

`Invoke-ServiceNowValidation.ps1` requires PowerShell 7, an explicit `-Profile` and `-EnvPath` or `-Instance` for live work. It uses the local Table API wrapper for discovery and record checks. `-Action` supports:

| Action | Required input | Behavior |
| --- | --- | --- |
| `DiscoverTests`, `DiscoverSuites` | optional `-Name`, `-Limit` | Reads `sys_atf_test` or `sys_atf_test_suite`. |
| `RunSuite` | `-SysId` (suite), explicit target, `-NonProductionConfirmed` | Dry run by default. `-Apply` starts a suite through `POST /api/sn_cicd/testsuite/run`; returns a progress ID. |
| `GetProgress` | `-SysId` (progress) | Reads CI/CD progress. On completion, use `links.results.id`. |
| `GetSuiteResult` | `-SysId` (result) | Reads the CI/CD suite result. |
| `RunPointScan` | `-Table`, `-SysId` (record), explicit target, `-NonProductionConfirmed` | Dry run by default. `-Apply` starts a narrow Instance Scan. |
| `GetScanResult` | `-SysId` (progress) | Reads Instance Scan progress and finding links. |
| `CheckRecord` | `-Table`, `-SysId` or `-Query`, `-ExpectedField`, `-ExpectedValue` | Reads only `sys_id` and the expected field by default. A missing field cannot pass. |
| `CheckPersona` | `-SysId` (user) | Checks active user and visible role grants. |
| `CheckFlow` | `-SysId` (flow definition) | Reads `sys_hub_flow` name and active state; does not prove execution. |
| `CheckFlowExecution` | `-SysId` (context), `-ExpectedValue` (verified terminal state) | Compares the actual context state. Verify the downstream record independently. |
| `CheckAccess` | `-Table`, record `-SysId`, `-PersonaUserSysId`, `-PersonaProfile`, `-PersonaEnvPath`, `-ExpectedAccess Allow/Deny` | Verifies persona credential user name matches the supplied user, then reads the exact record as that persona. Only exact read success or HTTP 403 is conclusive; other outcomes are `Inconclusive`. |

Example: `pwsh scripts/Invoke-ServiceNowValidation.ps1 -Action RunSuite -SysId <suite-sys-id> -Profile PDI -EnvPath <private-env-path> -NonProductionConfirmed -Apply`.

The CI/CD endpoints may be unavailable or require `admin` or `sn_cicd` automation roles. A suite with UI steps needs a scheduled Client Test Runner or supported headless runner. Do not treat a role grant, record read, or server-side test as proof of effective ACL, UI, or flow execution. Validate those in a non-admin session and inspect ATF step results. Check retention on the target. [ServiceNow CI/CD API](https://www.servicenow.com/docs/r/api-reference/rest-apis/cicd-api.html), [ATF results](https://www.servicenow.com/docs/r/application-development/automated-test-framework-atf/atf-test-results-module.html).

`Manage-ServiceNowTestFixture.ps1` creates only a synthetic `incident` with a neutral unique ownership marker. Supply `-Profile`, `-Instance` or `-EnvPath`, `-ManifestPath`, and `-NonProductionConfirmed`; add `-Apply` to create or delete. Before POST it writes a pending manifest with CreateNew, bound to the resolved instance and principal. If POST fails or its outcome is unknown, retain that manifest and investigate the marker manually. `Inspect` reads the current record. `Cleanup` requires a completed manifest and verifies instance, principal, exact sys_id and both marker fields before deleting. Dry run is the default. The manifest is retained after deletion as an audit record. Never use this utility for production data; a production profile is rejected.

Reusable patterns live in `assets/templates/`: server-side validation, thin Business Rule and Script Include, GlideAjax, scoped input checks, integration idempotency and pagination, catalog validation, Workspace actions, accessible portal widget, ATF, and a bounded dry-run Fix Script. These are starting patterns; replace placeholders and execute acceptance tests in the target instance.

`Test-ServiceNowScriptQuality.ps1 -Path <script-or-directory>` gives an offline heuristic report for unbounded queries, `gs.sleep`, and workflow bypass. `-FailOnFinding` exits nonzero. Review findings manually.
