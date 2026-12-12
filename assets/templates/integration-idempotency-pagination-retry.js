// Pseudocode for an outbound integration worker. Adapt to the vendor API contract.
// Durable work key: source table + source sys_id + operation version.
// Store the key and remote id/status in a dedicated integration ledger with a unique index.
function processPage(client, cursor, ledger) {
  var response = client.getPage(cursor); // set a bounded timeout
  if (response.status === 429 || response.status >= 500) {
    // Retry only safe GETs or POSTs with a vendor-supported idempotency key.
    throw new Error('Retry later using Retry-After and bounded exponential backoff');
  }
  if (response.status !== 200) throw new Error('Stop and inspect permanent response');
  response.items.forEach(function(item) {
    var key = 'source:' + item.id + ':v1';
    if (ledger.isComplete(key)) return;
    ledger.reserve(key); // atomic unique-key reservation
    ledger.markComplete(key, item.remoteId); // reconcile ambiguous outcomes before retry
  });
  return response.nextCursor || null; // persist cursor after page completion
}
