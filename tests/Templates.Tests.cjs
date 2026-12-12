const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const root = path.join(__dirname, '../assets/templates');
const load = name => fs.readFileSync(path.join(root, name + '.js'), 'utf8');
for (const f of fs.readdirSync(root).filter(f => f.endsWith('.js'))) {
  new vm.Script(fs.readFileSync(path.join(root, f), 'utf8'), {filename:f});
}
const ctx = vm.createContext({Class:{create:()=>function(){}}, gs:{info:()=>{}}});
vm.runInContext(load('scoped-validation'), ctx);
const validator = new ctx.ScopedValidator();
assert.equal(validator.validate(' example ').value, 'example');
assert.equal(validator.validate('<script>').valid, false);
vm.runInContext(load('integration-idempotency-pagination-retry'), ctx);
const ledger = new Map();
const actions = {
  isComplete:key=>ledger.has(key),
  reserve:key=>assert(!ledger.has(key)),
  markComplete:(key,id)=>ledger.set(key,id)
};
const page = {getPage:()=>({status:200,items:[{id:'id',remoteId:'abc'}],nextCursor:'2'})};
assert.equal(ctx.processPage(page,null,actions),'2');
ctx.processPage(page,null,actions);
assert.equal(ledger.size,1);
assert.throws(()=>ctx.processPage({getPage:()=>({status:429})},null,actions), /Retry/);
assert.throws(()=>ctx.processPage({getPage:()=>({status:400})},null,actions), /permanent/);
let writes = 0;
ctx.GlideRecord = function() {
  let i = 0;
  this.addQuery=this.query=()=>{};
  this.setLimit=n=>assert(n>0 && n<=100);
  this.next=()=>i++===0;
  this.getUniqueValue=()=> 'test';
  this.update=this.setValue=()=>{writes++};
};
vm.runInContext(load('bulk-fix-script'),ctx);
assert.equal(writes,0);
ctx.g_form={getValue:()=>'',showFieldMsg:()=>{}};
vm.runInContext(load('catalog-validation'),ctx);
assert.equal(ctx.onSubmit(),false);
ctx.g_form.getValue=()=> 'valid';
assert.equal(ctx.onSubmit(),true);
console.log('PASS template syntax, input handling, duplicate processing, retries and dry run');
