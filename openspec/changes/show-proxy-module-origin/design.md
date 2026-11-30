# Design

## Context

Every proxy module of this installation carries the custom module property `_origin`, which names the module that runs the hardware:

```json
"_origin": {"equipment_id": "cryo_rack.psi.ch", "module": "cryo"}
```

It names the root, not the next node upstream, so every proxy layer carries the same value. `equipment_id` is the origin node's `equipment_id` property and `module` the module's name on that node.

Current code:

- `DescribeMessageTransformer` puts every non-standard module property into `Module.custom_properties`, so `_origin` is stored today, for live and for stored sessions. The map has atom keys before it is stored and string keys when loaded.
- The module detail lists custom properties as raw values (`SecopComponents.custom_properties/1`).
- The dashboard LiveView holds `active_nodes`, a map of node summaries with `host`, `port` and `equipment_id` for every connected node, kept up to date as nodes come and go. A module is addressed by `/dashboard?node=<host>:<port>&module=<name>`.

## Goals / Non-Goals

**Goals:**

- A user sees at a glance that a module is a proxy, and can get to the module it copies.
- No change to how anything is recorded or stored.

**Non-Goals:**

- Deduplicating stored readings or combining histories (see proposal).
- Showing the proxies of a module on its origin.

## Decisions

### 1. `_origin` marks a proxy module

`Module.origin/1` returns `%{equipment_id: _, module: _}` when `custom_properties` holds `_origin` as an object with two non-empty strings under `equipment_id` and `module` (keys read as strings or atoms), else `nil`. `Module.proxy?/1` is `origin/1 != nil`. Both are pure functions on the loaded record: no query, no column, and stored sessions qualify too.

A malformed `_origin` is treated as absent. It stays visible as a raw custom property in the module detail, which is where a user would look for it; nothing is logged.

Alternative considered: the `frappy.proxy.` prefix of the `implementation` property. It marks a frappy proxy but does not say what it copies. Rejected in favour of the declared origin.

### 2. Showing it

- The module card gets a `proxy` badge (daisyUI `badge`) when `Module.proxy?/1`. So do an acquisition card and its channel tiles, and the header of the module detail, which is the only place a stored session shows it: the data browser has no cards.
- The module detail gets a property "proxy of" with `<module> on <equipment_id>`.
- On the dashboard, "proxy of" is a link to `/dashboard?node=<host>:<port>&module=<module>` when exactly one connected node in `active_nodes` has the declared `equipment_id`. `active_nodes` keeps nodes that lost their connection; they do not count. With none it is plain text marked "not connected"; with several it is plain text, since the origin cannot be told apart. Whether that node really has a module of that name is not checked; the dashboard already handles an unknown module name.
- The link follows `active_nodes`, so it appears when the origin node connects and goes when it disconnects, without a reload.
- Stored-session views that render the same components show the badge and the plain text; they have no live node to link to.
- `_origin` keeps being listed among the custom properties.

## Risks / Trade-offs

- [A proxy declares an origin it does not copy] → The link leads to the wrong module. The declaration is trusted; it is corrected on the node.
- [`equipment_id` is not unique among connected nodes] → No link is shown.
- [Every proxied module is stored once per node that exposes it] → Accepted; this change does not touch storage.

## Migration Plan

None: no schema change, no new process. A normal deploy.
