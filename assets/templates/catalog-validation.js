// Catalog client script (onSubmit). Mirror critical checks server side.
function onSubmit() {
  var value = (g_form.getValue('requested_for') || '').trim();
  if (value) return true;
  g_form.showFieldMsg('requested_for', 'Choose a requested for user.', 'error');
  return false;
}

// Server-side policy: validate the referenced user before fulfillment.
function validRequestedFor(id) {
  if (!/^[0-9a-f]{32}$/i.test(id || '')) return false;
  var user = new GlideRecordSecure('sys_user');
  return user.get(id) && /^(1|true)$/.test(user.getValue('active'));
}
