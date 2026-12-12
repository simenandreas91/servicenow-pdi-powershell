// Client callable Script Include. Add role/ACL checks before returning sensitive data.
var LookupHelper = Class.create();
LookupHelper.prototype = Object.extendsObject(global.AbstractAjaxProcessor, {
  getLabel: function() {
    var id = this.getParameter('sysparm_record_id');
    if (!/^[0-9a-f]{32}$/i.test(id || '')) return '';
    var gr = new GlideRecordSecure('incident');
    return gr.get(id) ? gr.getDisplayValue('number') : '';
  },
  type: 'LookupHelper'
});

// Client script; use asynchronous callback, not getXMLWait.
var ajax = new GlideAjax('x_scope.LookupHelper');
ajax.addParam('sysparm_name', 'getLabel');
ajax.addParam('sysparm_record_id', g_form.getUniqueValue());
ajax.getXMLAnswer(function(label) { if (label) g_form.addInfoMessage(label); });
