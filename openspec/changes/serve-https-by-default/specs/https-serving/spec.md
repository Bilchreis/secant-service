# Spec Delta

## Purpose

Makes sure that browsers and scripts reach the service only over an encrypted connection, in every installation and without any setup, and defines which certificate the service uses.

## ADDED Requirements

### Requirement: Content only over HTTPS
The service SHALL serve its pages, live connections, exports and static files only over HTTPS. This SHALL be the default of the supplied image, without any setting. The session cookie SHALL be marked as one that browsers send only over HTTPS.

#### Scenario: Image started without HTTPS settings
- **WHEN** the image is started with only the settings that were required before
- **THEN** the dashboard is served over HTTPS on the port that served plain HTTP before, with live values

#### Scenario: Warning accepted
- **WHEN** a user accepts the warning about the self-signed certificate and opens the dashboard
- **THEN** the live connection works, without another warning

#### Scenario: Old address
- **WHEN** a browser or script requests `http://beamline-host:4001/dashboard`, or tries to open a live connection there without encryption
- **THEN** it gets an error and no content, and nothing else on the service is affected

### Requirement: A certificate without setup
When the operator provides no certificate, the image SHALL use a self-signed one, which it makes at the first start for the name that the container sees, that name with `.local`, `localhost`, and the IPv4 addresses it sees. With the supplied compose file these are the host's. It SHALL NOT be usable to sign other certificates. The key SHALL be readable only by the user the service runs as. Making it SHALL NOT need a network connection.

#### Scenario: First start in an isolated network
- **WHEN** the supplied compose file is started for the first time on a host without access to the internet
- **THEN** it makes a certificate that contains the host's name, the same with `.local`, `localhost` and the host's IPv4 addresses, and serves HTTPS with it

#### Scenario: Script that trusts the certificate
- **WHEN** a script is given this certificate as the one to trust, and requests an export by a name or address in it
- **THEN** it gets the export

#### Scenario: Stopped while the certificate is made
- **WHEN** the service is killed while it makes the certificate, and is started again
- **THEN** it has a complete certificate and key that belong together, and starts

#### Scenario: Certificate can't be stored
- **WHEN** the directory for the certificate can't be written
- **THEN** the service does not start, and says which directory it needs to write

### Requirement: The self-signed certificate is kept
The service SHALL use the same self-signed certificate after a restart and after an update of the image with the supplied compose file, so that users don't have to accept a new one. It SHALL NOT be replaced when the host's name or addresses change.

#### Scenario: Host gets another address
- **WHEN** the host gets another IPv4 address, and a user opens the service there
- **THEN** the service uses the same certificate, and after the warning is accepted for the new address the pages and live values work

#### Scenario: Update with an older compose file
- **WHEN** an installation whose compose file has no volume for the certificate is updated twice with `docker compose pull` and `docker compose up -d`
- **THEN** the certificate after the second update is the one from after the first

#### Scenario: Removed and created again
- **WHEN** the supplied compose project is taken down and started again
- **THEN** the service uses the same certificate as before

### Requirement: Certificate of the operator
When the operator sets the paths of a certificate and its key, the service SHALL use these and make none of its own. The certificate file can contain the intermediate certificates. After the files are replaced, a command SHALL make the service use them for new connections, whatever their modification time, without a restart and without a gap in the recordings.

#### Scenario: Certificate provided
- **WHEN** `SSL_CERT_PATH` and `SSL_KEY_PATH` name a certificate with its intermediate certificates and its key
- **THEN** a browser that trusts the authority opens the dashboard without a warning

#### Scenario: Certificate renewed
- **WHEN** both files are replaced by renewed ones that were created hours before, and the reload command is run, while nodes are recorded
- **THEN** new connections get the renewed certificate, open pages stay connected, and the recording spans go on

### Requirement: An unusable certificate is reported at the start
When the certificate or key of the operator is missing, can't be read, is protected by a password, or the two don't belong together, the service SHALL end before it connects to a node or changes a session, and name the file and the reason in its log. An expired certificate SHALL be logged as a warning and SHALL NOT keep the service from starting.

#### Scenario: Key not readable
- **WHEN** the service is started with a key file that the user it runs as can't read
- **THEN** it ends, the log names the file and that it can't be read, and no session has changed

#### Scenario: Key of another certificate
- **WHEN** the key does not belong to the certificate
- **THEN** the service ends and says so

#### Scenario: Only one of the two is set
- **WHEN** only one of `SSL_CERT_PATH` and `SSL_KEY_PATH` is set
- **THEN** the service ends, names the missing setting, and makes no certificate of its own

#### Scenario: Expired certificate
- **WHEN** the host restarts after the certificate has expired
- **THEN** the service starts and records, and logs a warning with the date of expiry

### Requirement: Plain HTTP only on request
The service SHALL serve content over plain HTTP only when `HTTPS` is set to `off`. It SHALL then log a warning at every start. Any value other than `on` and `off` SHALL keep it from starting.

#### Scenario: Turned off
- **WHEN** the service is started with `HTTPS=off`
- **THEN** it serves its pages over plain HTTP on the same port, makes no certificate, ignores the certificate settings, and logs a warning

#### Scenario: Mistyped
- **WHEN** the service is started with `HTTPS=false`
- **THEN** it ends, names the allowed values, and makes no certificate

### Requirement: Works behind a proxy
A proxy that talks HTTPS to the service and passes on the host name of the request SHALL need no further setting in the service.

#### Scenario: Proxy on the standard port
- **WHEN** a proxy serves `https://recorder.example` and passes the requests on to the service over HTTPS with that host name
- **THEN** the dashboard is shown with live values

### Requirement: No image that serves content over plain HTTP
The automatic build of the image SHALL fail, and publish nothing, if the built image with its default settings serves a page over plain HTTP, or does not serve the page over HTTPS.

#### Scenario: Change that brings back plain HTTP
- **WHEN** a pull request makes the image serve pages over plain HTTP
- **THEN** its image check fails
