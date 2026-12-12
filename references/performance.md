# Performance review

Start with a scoped use case and a baseline on a non-production instance. Record user role, data volume, timing, query count, and the expected output. Compare after each change under the same conditions. A fast admin test does not establish non-admin or production performance.

- Bound queries with an indexed predicate and `setLimit`; request only needed fields. Use `Get-ServiceNowIndexedImpact.ps1` and the target instance's indexes before changing a query.
- Avoid synchronous `gs.sleep`, repeated queries inside loops, unnecessary dot walking, and broad `GlideRecord` scans.
- Check the full user path: server transaction, ACLs, client script, Workspace or portal render, and external calls. A single fast script may still leave a slow page.
- Run `Test-ServiceNowScriptQuality.ps1` for a first pass, then inspect each flagged callsite. It does not estimate cost or detect every bad query.
- For repeatable suite timing, the CI/CD ATF suite endpoint supports `is_performance_run`, but interpretation needs a consistent runner and representative data. This utility currently starts functional runs only.

See the [CI/CD API](https://www.servicenow.com/docs/r/api-reference/rest-apis/cicd-api.html) and [ATF run comparison](https://www.servicenow.com/docs/r/application-development/automated-test-framework-atf/atf-compare-runs.html).
