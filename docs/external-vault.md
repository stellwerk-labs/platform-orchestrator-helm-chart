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
- A TLS certificate that the containers trust, see
  [Trust a private CA](#trust-a-private-ca).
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

For a namespace in Vault Enterprise or OpenBao, set
`global.config.VAULT_NAMESPACE`. Do not make it part of the paths.

For a fresh Helmfile installation with external Vault set `installVault: false`.
In an existing installation this uninstalls the OpenBao release. Retain the old
release and storage until the migration and recovery checks are complete.

### Trust a private CA

Store the CA certificate in a Secret and mount it next to the system
certificates of both services:

```yaml
control-plane:
  configurationProfiles:
    vaultTrust: &vaultTrust
      enabled: true
      secretFiles:
        - name: vault-ca
          secretName: vault-ca
          key: ca.crt
          mountPath: /etc/ssl/certs/vault-ca.crt
data-plane:
  configurationProfiles:
    vaultTrust: *vaultTrust
```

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

A `kubernetes` method must reach the API server of the cluster. Outside the
cluster it also needs a `token_reviewer_jwt` from a service account with the
cluster role `system:auth-delegator`: the login tokens are not valid for the API
server.

A `jwt` method only needs the public keys of the cluster's token issuer. If the
Vault cannot reach the issuer, set `jwt_validation_pubkeys` instead of
`oidc_discovery_url`:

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

**Any other method.** Let a Vault Agent sign in and write the token to a file.
The services read the file again every second. With the Vault Agent Injector, for
example for AWS IAM, and the same for `control-plane`:

```yaml
data-plane:
  config:
    VAULT_AUTH: "file:/vault/secrets/token"
  podAnnotations:
    vault.hashicorp.com/agent-inject: "true"
    vault.hashicorp.com/agent-inject-token: "true"
    vault.hashicorp.com/auth-type: aws
    vault.hashicorp.com/auth-path: auth/clusters/production
    vault.hashicorp.com/auth-config-type: iam
    vault.hashicorp.com/auth-config-role: orchestrator-data-plane
```

The injected agent does not use the settings of the services. Set its address
with the annotation `vault.hashicorp.com/service`, a namespace with
`vault.hashicorp.com/namespace`, and a private CA with
`vault.hashicorp.com/tls-secret` and `vault.hashicorp.com/ca-cert`.

Do not mount the token from a Secret. The Pod would never see a new one.

## When the Vault does not answer

- Running Deployments go on. The Data Plane retries the Runner check until the
  time limit of the Deployment, also when the Vault refuses the request. If a
  Deployment runs into its time limit, look for a missing policy in the log of
  the Data Plane.
- New Deployments fail at the start, and logs cannot be read.
- Control Plane and Data Plane exit when they can no longer renew their token.
  They start again and wait for the Vault.

`/health` of both services does not include the Vault. Monitor it separately.

## Back up and restore

Back up the databases of the Control Plane and the Data Plane first, then the
Vault. After a restore, the Vault must be as recent as the databases or newer.
An older Vault can lack key versions or secrets that the databases refer to.

## Switch an existing installation

Perform the Core upgrade with the current Vault address, namespace and mount
paths. Validate old Runner credentials and historical log access after the
upgrade. Schedule a separate maintenance window to change the Vault or mounts.
KV references track a path and version but no mount. While old and new pods
overlap, the same version number can resolve to different data on either mount.

1. Prepare and validate the target auth roles, KV v2 and Transit engines. Keep
   the old mounts and take a coordinated database and Vault backup. Verify how
   you will restore Runner credential references if you need to go back.
2. Finish or cancel running Deployments and open plans. Block new Deployments
   and user writes for the migration. Shut down the old Control Plane and Data
   Plane pods before allowing either service to use the new mounts.
3. Configure both services with the same target KV mount and restart them.
   Allow only maintenance access while you save the credentials for all
   affected Runners again. Also save the Infracost credential again if you use
   cost estimation. A successful Vault login alone does not verify references.
4. With the new services, validate the credential and Transit paths using a
   test Deployment and fresh logs. Reopen user access after those checks pass.

On a connected Helm upgrade the chart checks statically configured KV and
Transit mounts against the existing Deployments. After entering the separate
maintenance window, acknowledge each exact change in the values for that
upgrade. For example, to move the KV engine from `secret` to `orchestrator/secret`:

```yaml
global:
  config:
    VAULT_KV_MOUNT: orchestrator/secret
  vaultMigration:
    acknowledgedMountChanges:
      VAULT_KV_MOUNT:
        from: secret
        to: orchestrator/secret
```

Use the `VAULT_TRANSIT_MOUNT` key for a Transit acknowledgement. Remove the
acknowledgements from your values after the migration. When mount paths come
from an external ConfigMap, a Secret or an environment substitution, confirm
their resolved values yourself. The live comparison is unavailable to offline
renders and Helm rollback.

Retain the old Transit encryption keys and key versions if you need historical
logs. Changing the data plane's Transit mount alone does not migrate ciphertext.
Plan a supported key migration or accept that those logs become inaccessible
through the new configuration. After new credentials or Transit keys are
written, restoring old values alone cannot roll back the switch. Restore the
matching credential references and old Vault data together. OpenTofu state and
running Environments are separate from this migration.
