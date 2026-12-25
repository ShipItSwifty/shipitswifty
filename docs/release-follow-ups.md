# Integration boundaries

- Play track updates guard unfinished releases. Isolated tests cover the request sent to Google Play. Only a live test app can establish how the service handles releases omitted from an update. Inspect the track before replacing releases or retrying an interrupted update.
- `replace_unfinished_release` with a staged rollout sends the completed releases and the new one, in one edit. Only a live test app can confirm that Google Play drops the draft that was left out.
- TestFlight distribution to external groups, What to Test and beta app review are covered by isolated tests of the requests. Only a live test app can confirm how Apple answers for each build state.
- MobileDevices manages simulator claims and finds `xcodebuild` test runs that use a simulator without one. It recognizes only runs whose destination names the simulator by `id=`. ShipIt checks before acquiring a claim, and its refusal names the process ID, never the arguments.
