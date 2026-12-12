// Script Include method for a scoped validation rule.
var ScopedValidator = Class.create();
ScopedValidator.prototype = {
  validate: function(input) {
    var value = String(input || '').trim();
    if (value.length < 3 || value.length > 120) return { valid: false, reason: 'Length must be 3 to 120' };
    if (!/^[A-Za-z0-9 ._-]+$/.test(value)) return { valid: false, reason: 'Unsupported characters' };
    return { valid: true, value: value };
  },
  type: 'ScopedValidator'
};
