# keycloak-operator

Keycloak Operator

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| image.repository | string | `"quay.io/keycloak/keycloak-operator"` |  |
| image.tag | string | `"26.8.4@sha256:17d3de5aec1e6620717fd9db55c73bc61b8650a8c8586f53de2bfecb9ff95df6"` |  |
| keycloakImage.repository | string | `"quay.io/keycloak/keycloak"` |  |
| keycloakImage.tag | string | `"26.8.4@sha256:787cf57bff6f1b363a17e15bb87e08b9807159c67c22dc643cf794b740157504"` |  |

## Upgrading

The Operator and default server images are pinned separately. Existing Keycloak
resources can keep their explicit server image while the Operator is upgraded.
The chart watches all namespaces and binds its controllers to the ServiceAccount
in the release namespace.

Back up and rehearse restoration of the Keycloak database before changing the
server version. See the [security maintenance guide](../../docs/security-maintenance.md).
