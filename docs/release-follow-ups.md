# Integration boundaries

- Play track updates guard unfinished releases. Isolated tests cover the request sent to Google Play. Only a live test app can establish how the service handles releases omitted from an update. Inspect the track before replacing releases or retrying an interrupted update.
- MobileDevices manages simulator claims. The pinned package has no API for detecting an unrelated running Xcode test. ShipIt checks local processes before acquiring a claim and excludes process arguments from refusal messages.
