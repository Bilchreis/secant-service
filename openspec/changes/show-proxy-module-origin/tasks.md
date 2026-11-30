# Tasks

## 1. Recognising proxy modules

- [x] 1.1 Load the `ash-framework` skill. Add `Module.origin/1` and `Module.proxy?/1` to `SecNodes.Module` as plain functions on the loaded record. Verify with unit tests for the four scenarios of "Proxy modules declare their origin", `_origin` with string keys and with atom keys, and empty strings.

## 2. Showing the origin

- [x] 2.1 Load the `daisyui` skill. Add the `proxy` badge to the module card in `module_grid.ex`, with an element id per module. Verify with a LiveView test for the scenario "Proxy on the dashboard".
- [x] 2.2 Add the "proxy of" property to `module_detail.ex`: the declared module and equipment id, as a link to `/dashboard?node=<host>:<port>&module=<module>` when exactly one node in `active_nodes` has that equipment id, with "not connected" when none has, plain when several have or when no node list is given. Verify with LiveView tests on element ids for the scenarios "Origin connected", "Origin not connected", "Equipment id not unique", "Proxy of a proxy" and "Origin connects while the detail is open" (the last by adding the node to the running view), and that following the link selects the origin's module.
- [x] 2.3 Check which stored-session views render the module card and detail, and make them show the badge and the plain text. Verify with a LiveView test for the scenario "Stored session" of "The origin is shown and linked".

## 3. Finish

- [x] 3.1 Check the result in the running dev server with a node that declares `_origin` (the user's dev server; do not start another).
- [x] 3.2 Run `mix precommit` and fix what it reports.
