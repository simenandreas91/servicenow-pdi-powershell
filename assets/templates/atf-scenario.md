# ATF scenario: record security

1. Create a dedicated synthetic test record in a non-production instance.
2. Impersonate the allowed role user. Open the record and assert the expected field and action are visible.
3. Impersonate the denied role user. Assert access is denied or the protected field/action is absent.
4. Exercise the action and assert the server-side record outcome.
5. Delete the test record through an ATF cleanup step and review step logs.

Run the suite through `Invoke-ServiceNowValidation.ps1 -Action RunSuite` after verifying the target and supplying `-Apply`. UI steps require a scheduled or supported headless runner. Record exact result IDs and inspect failures before rerunning.
