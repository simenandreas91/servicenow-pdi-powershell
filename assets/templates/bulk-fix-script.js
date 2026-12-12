// Fix Script: set dryRun=true for review, then change only after approval.
var dryRun = true;
var maxRows = 100;
var changed = 0;
var gr = new GlideRecord('incident');
gr.addQuery('sys_id', 'REPLACE_WITH_EXACT_TARGET_SYS_ID');
gr.setLimit(maxRows);
gr.query();
while (gr.next()) {
  gs.info((dryRun ? 'Would update ' : 'Updating ') + gr.getUniqueValue());
  if (!dryRun) {
    gr.setValue('u_reviewed', 'true'); // replace with approved field/value
    gr.update();
    changed++;
  }
}
gs.info('Updated rows: ' + changed + '; dry run: ' + dryRun);
