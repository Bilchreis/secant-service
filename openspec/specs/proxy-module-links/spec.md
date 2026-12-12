# proxy-module-links Specification

## Purpose
Recognises modules that are proxies of a module on another node from the origin they declare, and shows that origin, so that a user can tell a proxy from the module that runs the hardware and get from one to the other.

## Requirements

### Requirement: Proxy modules declare their origin
A module whose custom property `_origin` is an object with a non-empty string `equipment_id` and a non-empty string `module` SHALL be a proxy module of the module of that name on the node with that equipment id, both live and in a stored session. Any other module SHALL NOT be a proxy module, whatever else its description says.

#### Scenario: Declared origin
- **WHEN** a node describes the module `cryo_p` with `"_origin": {"equipment_id": "rack1", "module": "cryo"}`
- **THEN** `cryo_p` is a proxy module of `cryo` on `rack1`

#### Scenario: Frappy proxy without the property
- **WHEN** a node describes a module with `"implementation": "frappy.proxy.Cryostat_"` and no `_origin`
- **THEN** the module is not a proxy module

#### Scenario: Malformed origin
- **WHEN** a node describes a module with `"_origin": "rack1:cryo"`
- **THEN** the module is not a proxy module, and `_origin` is still listed among its custom properties

#### Scenario: Stored session
- **WHEN** a stored session holds a module with a well-formed `_origin`
- **THEN** the module is a proxy module

### Requirement: Proxy modules are marked
A proxy module's card and the header of its detail view SHALL carry a proxy mark. A module that is not a proxy module SHALL NOT carry it.

#### Scenario: Proxy on the dashboard
- **WHEN** the dashboard shows a node with the proxy module `cryo_p` and the ordinary module `heater`
- **THEN** the card of `cryo_p` is marked as a proxy and the card of `heater` is not

### Requirement: The origin is shown and linked
The detail view of a proxy module SHALL name the declared origin, module and equipment id. On the dashboard it SHALL link to that module when exactly one connected node has that equipment id, SHALL say that the origin is not connected when none has, and SHALL show no link when several have. The link SHALL appear and disappear as the origin node connects and disconnects, without a reload of the page.

#### Scenario: Origin connected
- **WHEN** the detail of `cryo_p`, declaring `rack1` / `cryo`, is open and one connected node has the equipment id `rack1`
- **THEN** it names `cryo` on `rack1` with a link that opens `cryo` on that node's dashboard

#### Scenario: Origin not connected
- **WHEN** no connected node has the equipment id `rack1`
- **THEN** the detail names `cryo` on `rack1` as not connected, without a link

#### Scenario: Origin loses its connection
- **WHEN** the node `rack1` loses its connection while the detail of `cryo_p` is open
- **THEN** the link goes and the detail names `cryo` on `rack1` as not connected, although the node stays in the node list

#### Scenario: Origin connects while the detail is open
- **WHEN** the node `rack1` connects while the detail of `cryo_p` is open
- **THEN** the link appears without a reload

#### Scenario: Equipment id not unique
- **WHEN** two connected nodes have the equipment id `rack1`
- **THEN** the detail names `cryo` on `rack1` without a link

#### Scenario: Proxy of a proxy
- **WHEN** `cryo_pp` proxies the proxy `cryo_p` and both declare `rack1` / `cryo`
- **THEN** the detail of `cryo_pp` names and links `cryo` on `rack1`, not `cryo_p`

#### Scenario: Stored session
- **WHEN** a stored session with a proxy module is opened in the data browser
- **THEN** the module is marked as a proxy and its detail names the declared origin as text
