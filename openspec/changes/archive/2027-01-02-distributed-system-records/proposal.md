# Proposal

## Why

A distributed system exists only in the memory of the running service. After a restart while one of its nodes is off, the battery hotel turns back into a system of whatever node is there: its address stops working, and nobody is told that a node is missing. A distributed system also has no address of its own, only a made-up node name in the address of node systems, and nothing records which sessions belonged to it, which a historical view will need.

## What Changes

- The service keeps a record of each distributed system, identified by its root name, with the nodes that belong to it and the roles each one provided.
- A distributed system stays one for as long as it has a record: across restarts of the service, with a single node left, and with none. Missing nodes are named from the first page view after a restart.
- A distributed system has its own address, `/distributed/<root>`, and its subsystems have `/distributed/<root>.<role>`. **BREAKING**: `/systems/distributed/…` goes away. It was never in a release.
- Two nodes that claim one role, or give one system different types or versions, no longer take a known system apart. It stays as it was, without the newcomer, but **locked**: a warning names the conflict, and nothing except `stop` can be sent until it is resolved.
- A node does not silently take over the role of one that is disconnected or missing. That is a conflict too, ended by forgetting the absent node.
- **BREAKING**: a node's part of a system in conflict can no longer be operated in its system view, only on the node's dashboard.
- The Systems page also lists remembered systems none of whose nodes is running.
- A user can forget a disconnected or missing node that was retired, or a whole distributed system. Recorded sessions and their data are not touched.
- The service records which sessions contributed to which distributed system, from this change on.
- A database that is slow or down affects neither assembling nor the live views. What it missed is stored once it is back.

### Out of scope

- The historical view of a distributed system. It is the next change; this one only makes sure that its data is there.
- Finding the sessions that contributed before this change. The next change can derive them from the stored descriptions if they are wanted.
- Setting up, naming or describing a distributed system by hand, now or later: what a system is comes only from its nodes. The service remembers what they declared, and a user can only make it forget.
- Grouping systems and nodes into an experiment. That is a level above systems, set up by people, and may come as a change of its own.
- An identity other than the root name. Two setups that share one, and whose parts fit together from the start, are still taken for one system. Only the nodes can tell them apart, for which RFC-110 would need an id of the setup.
- A record of systems of a single node.
- Who may forget: the service has no accounts in use yet, so everyone who can write to a node can also forget.
- A SECoP endpoint that offers a distributed system to other clients.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `distributed-systems`: a distributed system is remembered with its nodes until it is forgotten; a conflict locks it instead of taking it apart; its sessions are recorded; it has an address of its own.
- `system-views`: the Systems page lists remembered systems without a running node; links to subsystems of a distributed system use the new address.
- `system-view-navigation`: a distributed system without a running node has no tab.
- `system-view-widgets`: a part is marked as missing with the name of its node also after a restart of the service.

`distributed-systems` is not in the main specs yet. The change of that name has to be archived before this one is; building this one does not wait for it.

## Impact

- **Database**: three new small tables and one migration. No change to existing tables or to hypertable data.
- **Code**: a new Ash domain for the records; `SecantServiceWeb.DistributedSystems`, which loads and stores them; the router; `SystemsLive.Show` and `SystemsLive.Index`; every place that builds a link to a system.
- **Nodes and recording**: untouched.
- **Definitions**: none has to change. Links that a body gets for its subsystems lead to the new address by themselves.
- **Docs**: the section on distributed systems in `guides/system-views.md`.
