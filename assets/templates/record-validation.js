// Paste into a ServiceNow server-side test step after replacing the two values.
// Keep the query narrow and fail if the expected record is absent.
var gr = new GlideRecord('incident');
if (!gr.get('REPLACE_WITH_32_CHARACTER_SYS_ID')) {
  throw new Error('Expected incident was not found');
}
if (gr.getValue('short_description') !== 'REPLACE_WITH_EXPECTED_VALUE') {
  throw new Error('Incident short description does not match');
}
