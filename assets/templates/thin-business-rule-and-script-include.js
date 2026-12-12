// AFTER Business Rule: condition and timing are configured on the record.
// Keep this wrapper small; the Script Include owns the rule.
(function executeRule(current, previous) {
  new x_scope.CasePolicy().apply(current, previous);
})(current, previous);

// Script Include in x_scope (separate artifact, client callable = false).
var CasePolicy = Class.create();
CasePolicy.prototype = {
  apply: function(current, previous) {
    if (!current || !current.isValidRecord()) throw new Error('Current record required');
    if (!previous || current.getValue('state') === previous.getValue('state')) return;
    gs.info('Case state changed: ' + current.getUniqueValue());
  },
  type: 'CasePolicy'
};
