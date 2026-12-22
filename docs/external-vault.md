# Use your own Vault or OpenBao

The Helmfile installs OpenBao next to the Platform Orchestrator. You can use an
existing HashiCorp Vault or OpenBao instead. This needs chart `0.14.0` or later.

Decide this before the first installation if you can. Secrets, encryption keys
and logs do not move from one store to another, see
[Switch an existing installation](#switch-an-existing-installation).

## What the Vault must provide

- A KV v2 engine with default settings. Do not set `cas_required` or
  `delete_version_after`.
- A Transit engine.
- An auth method of type `kubernetes` or `jwt`, with one role for the Control
  Plane and one for the Data Plane.
- A TLS certificate that the containers trust.
- Reads that always return the latest write. With several nodes, set
  `disable_standby_reads = true` on OpenBao `2.5.0` or later. For Vault
  Enterprise, send all requests to the active node: only there does
  `/v1/sys/health` answer with status `200`.

All paths are free to choose. Set them without a slash at the start or end:

```yaml
global:
  config:
    VAULT_URL: https://vault.example.com
    VAULT_AUTH_MOUNT: clusters/production
    VAULT_KV_MOUNT: orchestrator/secret
control-plane:
  config:
    VAULT_ROLE: orchestrator-control-plane
data-plane:
  config:
    VAULT_ROLE: orchestrator-data-plane
    VAULT_TRANSIT_MOUNT: orchestrator/transit
```

If you use the Helmfile, set `installVault: false`. In an existing installation
this uninstalls the OpenBao release.

## Policies

Replace `orchestrator/secret` and `orchestrator/transit` with your paths. The KV
rules are only needed for Runners of type `kubernetes`, which store cluster
credentials.

Control Plane:

```hcl
path "orchestrator/secret/data/platform-orchestrator/orgs/+/runners/+" {
  capabilities = ["create", "update"]
}
path "orchestrator/secret/metadata/platform-orchestrator/orgs/+/runners/+" {
  capabilities = ["delete"]
}
```

Data Plane:

```hcl
path "orchestrator/secret/data/platform-orchestrator/orgs/+/runners/+" {
  capabilities = ["read"]
}

# Repeat these three rules for every aes256-gcm96 key you use.
path "orchestrator/transit/keys/deployment-log-material" {
  capabilities = ["read"]
}
path "orchestrator/transit/encrypt/deployment-log-material" {
  capabilities = ["update"]
}
path "orchestrator/transit/decrypt/deployment-log-material" {
  capabilities = ["update"]
}

# Only with OIDC_ISSUER_URL.
path "orchestrator/transit/keys/oidc-provider-key" {
  capabilities = ["read"]
}
path "orchestrator/transit/sign/oidc-provider-key" {
  capabilities = ["update"]
}
```

With these policies the Data Plane cannot create keys. Create the ones you need
first, not exportable:

| Key | Type | Used for |
| --- | --- | --- |
| `deployment-log-material` | `aes256-gcm96` | Deployment logs and saved plans, always |
| `external-operation-material` | `aes256-gcm96` | Deployments started by a plugin |
| `cost-estimation-api-key` | `aes256-gcm96` | the Infracost credential |
| `oidc-provider-key` | `rsa-4096` | OIDC tokens for AWS and Google Cloud, with `OIDC_ISSUER_URL` |

You may rotate the keys. Keep all old versions: do not raise
`min_decryption_version` and do not trim. Stored data is not encrypted again
after a rotation.

## Sign in

**Kubernetes or JWT.** Both services request a token for their own service
account and send it with the role to `auth/<VAULT_AUTH_MOUNT>/login`. The third
part of `VAULT_AUTH` is the audience. Bind the roles to the service accounts
`platform-orchestrator-control-plane` and `platform-orchestrator-data-plane` in
the namespace of the release, with the audience `platform-orchestrator`.

A `kubernetes` method must reach the API server of the cluster. A `jwt` method
only needs the public keys of the cluster's token issuer:

```sh
vault auth enable -path=clusters/production jwt
vault write auth/clusters/production/config \
  oidc_discovery_url=https://issuer.example.com
vault write auth/clusters/production/role/orchestrator-data-plane \
  role_type=jwt user_claim=sub \
  bound_audiences=platform-orchestrator \
  bound_subject=system:serviceaccount:platform-orchestrator:platform-orchestrator-data-plane \
  token_policies=orchestrator-data-plane token_ttl=1h
```

**Any other method.** Let a Vault Agent sign in and write the token to a file,
and set `VAULT_AUTH: "file:/path/to/token"`. The services read the file again
every second. It must exist before they start and contain only the token,
without a line break at the end.

## When the Vault does not answer

- Running Deployments go on. The Data Plane retries the Runner check until the
  time limit of the Deployment.
- New Deployments fail at the start, and logs cannot be read.
- Control Plane and Data Plane exit when they can no longer renew their token.
  They start again and wait for the Vault.

`/health` of both services does not include the Vault. Monitor it separately.

## Back up and restore

Back up the databases of the Control Plane and the Data Plane first, then the
Vault. After a restore, the Vault must be as recent as the databases or newer.
An older Vault can lack key versions or secrets that the databases refer to.

## Switch an existing installation

1. Finish or cancel running Deployments and open plans.
2. Prepare the new Vault as above and change the Helm values.
3. Save the credentials of all Runners of type `kubernetes` again. Until then,
   their Deployments fail with an internal failure. Also save the Infracost
   credential again if you use cost estimation.

Logs from before the switch can no longer be read. OpenTofu state and running
Environments are not affected.
