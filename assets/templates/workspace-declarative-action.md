# Workspace declarative action pattern

1. Locate the active record page variant and its action assignment. Check audience and table applicability.
2. Create a declarative action named `Validate record` on the target table. Set a narrow condition, such as active records in the expected state, and assign a role.
3. Route the action to a supported client action/event that calls a scoped server API. Recheck authorization on the server; hidden buttons are not access controls.
4. Return a clear success or validation error and refresh only affected data resources.
5. Verify visibility and click behavior with an allowed and denied persona in the deployed Workspace. Use ATF Page Inspector where supported.

Do not copy a production page variant solely to add one action. Exact metadata fields vary by Workspace version.
