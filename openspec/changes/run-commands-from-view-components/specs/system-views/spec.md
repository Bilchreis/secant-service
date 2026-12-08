# Spec Delta

## ADDED Requirements

### Requirement: Views with state of their own
A view body SHALL be able to render a LiveView component defined in the definitions directory, in the live view and in the historical view alike. The component SHALL keep its state while the view's values update, and SHALL start anew when the page loads again, including after a definitions load.

#### Scenario: State survives value updates
- **WHEN** a view's component has recorded a user's choice and a parameter the view reads changes
- **THEN** the component still shows that choice, with the new value

#### Scenario: A definitions load
- **WHEN** the definitions directory is loaded again while a page with such a component is open
- **THEN** the page shows the view of the new definitions, with the component in its initial state

#### Scenario: The component raises
- **WHEN** a view's component raises while handling an event
- **THEN** only that view's page fails, as for a body that raises
