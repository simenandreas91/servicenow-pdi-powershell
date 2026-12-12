// Server-side diagnostic pattern. Replace the table and exact indexed filter.
var gr = new GlideRecord('incident');
gr.addQuery('sys_id', 'REPLACE_WITH_32_CHARACTER_SYS_ID');
gr.setLimit(1);
gr.query();
while (gr.next()) {
  gs.info('Validation incident: ' + gr.getUniqueValue());
}
