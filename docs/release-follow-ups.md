# Integration boundaries

- Play track updates guard unfinished releases. Isolated tests cover the request sent to Google Play. Only a live test app can establish how the service handles releases omitted from an update. Inspect the track before replacing releases or retrying an interrupted update.
- MobileDevices manages simulator claims and finds `xcodebuild` test runs that use a simulator without one. It recognizes only runs whose destination names the simulator by `id=`. ShipIt checks before acquiring a claim, and its refusal names the process ID, never the arguments.
