# Accessible portal widget pattern

```html
<section aria-labelledby="request-heading">
  <h2 id="request-heading">Request status</h2>
  <p ng-if="c.loading" role="status">Loading status…</p>
  <p ng-if="c.error" role="alert">{{::c.error}}</p>
  <button type="button" class="btn btn-default" ng-click="c.refresh()" ng-disabled="c.loading">Refresh status</button>
</section>
```

Server script: query only records the user may read with `GlideRecordSecure`, constrain the query to the current user's records, set a small limit, and return plain display values. Client controller: set `loading`, call `server.get`, update the status region, and retain focus on Refresh. Verify keyboard operation, contrast, screen reader announcement, and non-admin data isolation.
