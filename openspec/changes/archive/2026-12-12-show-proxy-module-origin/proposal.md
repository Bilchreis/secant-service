# Proposal

## Why

A SECoP system must be declared by the node that manages all of its modules, so a "combined" node that declares a system proxies the modules that run on other machines (frappy's `frappy.proxy`). The service then shows the same module on its origin node and on every node that proxies it, and nothing tells the user that these are one physical module or where it really runs.

## What Changes

- Recognise proxy modules from a property they declare. Every proxy module of this installation carries the custom module property `_origin`, `{"equipment_id": "<origin node>", "module": "<module name there>"}`, naming the module that runs the hardware. A proxy of a proxy declares the same origin as the proxy it copies.
- Mark proxy modules on the dashboard and in the stored-session views with a `proxy` badge.
- Show in the module detail which module it is a proxy of, and on the dashboard link to that module when its node is connected.

Out of scope:

- Storing the readings of a proxy and its origin once, or showing one combined history. Each node's modules are recorded independently, as today; the extra disk space is accepted. An earlier draft of this change shared the storage and was dropped: it put shared state into the recording path for a small saving.
- Showing on the origin which nodes proxy it.
- Changes to frappy or to `secant_client`. Adding `_origin` to the proxy modules is done on the nodes.
- Proxy modules that do not declare `_origin`: nothing is inferred from names, the `implementation` property or the data.
- Checking that a declared `_origin` is true.
- Anything about how systems are declared or shown (see `add-system-module-cards`).

## Capabilities

### New Capabilities
- `proxy-module-links`: recognising proxy modules from their declared origin and showing the origin.

### Modified Capabilities

None. `openspec/specs/` holds no specs yet.

## Impact

- `SecantService.SecNodes.Module`: two functions that read `_origin` from `custom_properties`, which already stores it. No migration.
- Dashboard module cards and module detail (`module_grid.ex`, `module_detail.ex`), and the stored-session views that render the same components.
- No change to recording, storage, cleanup or supervision. No new dependencies.
