# Agent Runners with the chart

From chart 0.13.0 a fresh installation with a hostname is ready for native
agents: the chart generates the keys, wires Deployment admission between IAM,
Core and the Data Plane, routes the agent APIs and, for self-signed
installations, issues every gateway certificate from one long-lived CA.
This guide covers the default path first; the choices come at the end.

## Before you install or upgrade

- Envoy Gateway and cert-manager run in the cluster (without Envoy Gateway,
  see [Choices](#choices)).
- Pods in the release namespace can reach `https://<API hostname>` (the value
  of `global.gatewayApi.backend.hostname`). The Data Plane calls Core there for
  every Deployment. Check it from inside the cluster:

  ```bash
  kubectl run -n platform-orchestrator --rm -it curl --image=curlimages/curl -- \
    curl -sv https://api.example.com/
  ```

  A certificate error is expected for a self-signed installation; a timeout or
  a name that does not resolve is not. Fix DNS or the load balancer first, or
  point the Data Plane at another authenticating gateway (see
  [Choices](#choices)). Otherwise every Deployment fails after the upgrade.
- Back up and test a restore of the Core, Data Plane, IAM and Keycloak
  databases. Database schemas only move forward.
- You install with a method that supports Helm's `lookup` (see
  [Installation methods and generated Secrets](#installation-methods-and-generated-secrets)),
  or you bring your own Secrets.

## Install or upgrade

The procedure below applies to the preceding RC set. The final RC prepares
separate drain and pause levels. Once the compatible set is published, use the
[maintenance-level upgrade procedure](maintenance-levels.md) for subsequent
upgrades. The upgrade into that feature still needs the existing procedure. Finish or
cancel open Rollouts while maintenance is off, before enabling maintenance in
step 3.

1. Remove these keys from your values if you copied them from an earlier
   chart: `control-plane.gatewayApi.route`, `data-plane.gatewayApi.route`,
   `data-plane.gatewayApiOidc.route`, `iam.gatewayApi.route`. The routes are
   part of the chart now, and rendering fails while one is set.
2. Remove copied image tags, and a copied `deploymentAdmission.enabled: false`
   unless you mean to run without admission.
3. On an existing installation, turn on installation maintenance
   (Administration > Maintenance, **Enable maintenance mode**) and wait for
   running Deployments to finish. IAM, Core and the Data Plane restart and
   migrate their databases.
4. Install or upgrade:

   ```bash
   helm upgrade --install platform-orchestrator \
     oci://ghcr.io/stellwerk-labs/charts/platform-orchestrator \
     --version <chart version> --namespace platform-orchestrator -f site.yaml \
     --wait --timeout 15m
   ```

5. With the default `selfSigned` issuer, trust the chart's CA once in
   browsers and command-line tools (step 1 of the next section). The upgrade
   re-issues the gateway certificates from that CA.
6. Check that all pods are ready, then turn maintenance off (Administration >
   Maintenance, **Disable maintenance mode**): during maintenance the Data
   Plane refuses every Deployment, plan-only ones included. Then check that a
   plan-only Deployment on an existing Runner succeeds and that the Console's
   pipeline pages load. A plan does not ask Core for admission; the first
   Deployment that applies does.

With TLS on, the API, the Console, OIDC discovery and Keycloak are served over
HTTPS only: a request to `http://` gets a 308 redirect to `https://`. Configure
octl, Terraform and every other client with `https://`. The redirect needs an
Envoy Gateway that accepts status 308. Chart 0.13.0 is tested with Envoy
Gateway v1.9.3; on v1.6.1 the redirect route is Not Accepted and plain HTTP
answers 404, while HTTPS is unaffected. Upgrade Envoy Gateway before or with
the chart.

## Connect an agent

The install notes (`helm status platform-orchestrator`) print the commands
below for your installation. An agent needs three things:

1. **The gateway CA** (`gateway_ca_file`), when the chart issues the API
   certificate. Give the agent the CA, not the certificate: certificates
   renew, the CA stays. With the default `selfSigned` issuer it is in the
   chart's CA Secret (with the `ca` issuer, read `ca.crt` of
   `api-platform-orchestrator-cert` instead):

   ```bash
   kubectl -n platform-orchestrator get secret platform-orchestrator-issuer-ca \
     -o jsonpath='{.data.ca\.crt}' | base64 -d > gateway-ca.crt
   ```

2. **The verification key** (`public_key_file`), the base64 of the raw
   Ed25519 public key that verifies the Data Plane's pipeline commands:

   ```bash
   kubectl -n platform-orchestrator get secret platform-orchestrator-secrets \
     -o jsonpath='{.data.pipelineSigningKey}' | base64 -d |
     openssl pkey -pubout -outform DER | tail -c 32 | base64
   ```

   The Data Plane logs the same key at start-up as
   `pipeline_verification_key`. Compare the two when an agent refuses
   commands.

3. **The runner gateway URL**, `https://<API hostname>/runner-gateway`.

Install the agent chart in native mode with these, register the agent as a
native agent and point the Runner rules at it.

## What the chart sets up

| Piece | Where | Default |
|---|---|---|
| Pipeline signing key | `pipelineSigningKey` in `platform-orchestrator-secrets` | Ed25519 key, PKCS#8 PEM, generated once and kept |
| Admission token | `deploymentAdmissionToken` in `platform-orchestrator-secrets` | `SU-` and 64 base64url characters, generated once and kept |
| Admission principal | IAM, `iam.configurationProfiles.deploymentAdmission` | Provisioned at start from the token, under the fixed UUID `00000000-0000-7200-8000-000000000001` |
| Core's admission identity | `control-plane.configurationProfiles.deploymentAdmission` | That UUID |
| Data Plane admission | `data-plane.configurationProfiles.deploymentAdmission` | Calls `https://<API hostname>` with the token |
| Data Plane trust | `data-plane.configurationProfiles.coreTrust` | Trusts the chart-issued CA next to the system roots, when the chart's issuer is `selfSigned` or `ca` |
| Gateway CA | Certificate, Secret and Issuer `<issuerRef.name>-ca`, by default `platform-orchestrator-issuer-ca` | For the `selfSigned` issuer: 10 years, the key never rotates |
| Runner gateway | `RUNNER_GATEWAY_DEPLOYMENT_AUTHORITY_DP_URL` | The Data Plane Service: job Runners keep access only to their own Deployments |

The token is as sensitive as the admin token: it authorizes Deployment
admission for every organization and does not expire.

## Rotate

**Admission token.** IAM and the Data Plane read it only at start. Write a new
token (`SU-` followed by at least 44 base64url characters, for example
`printf 'SU-%s' "$(openssl rand -base64 48 | tr '+/' '-_')"`) into
`deploymentAdmissionToken` of `platform-orchestrator-secrets`, then run
`helm upgrade`: it restarts both together, and admission fails until both
have restarted. Restart both yourself if you change the Secret without a
`helm upgrade`.

**Signing key.** Every agent accepts exactly one verification key. A new key
needs every agent switched to the new public half at the same time, and
commands in flight are lost. Plan it as a maintenance step.

## Installation methods and generated Secrets

The chart keeps generated values through Helm's `lookup`, which reads the
existing Secret during an install or upgrade.

- **Can use the generated defaults:** `helm install` and `helm upgrade`,
  helmfile, and tools that run Helm's install and upgrade against the cluster,
  such as the Terraform Helm provider or Flux.
- **Must bring their own Secrets:** `helm template` piped to `kubectl apply`,
  and GitOps tools that render with `helm template`, such as Argo CD. There
  `lookup` returns nothing, so every render writes new values into the
  Secret. Running pods keep the old ones until they restart; from the Data
  Plane's next restart its new signing key breaks every agent's trust, and
  from the first restart of IAM or the Data Plane admission fails until both
  run with the same new token.

To bring your own, create the Secrets once and point the profiles at them.
Lists replace each other in Helm, so repeat each `secretFiles` entry in full:

```yaml
data-plane:
  configurationProfiles:
    pipelineSigning:
      secretFiles:
        - name: pipeline-signing-key
          secretName: agent-signing-key-v1      # holds signing-key.pem
          key: signing-key.pem
          mountPath: /var/run/secrets/stellwerk/pipeline/signing-key.pem
    deploymentAdmission:
      secretFiles:
        - name: deployment-admission-core-token
          secretName: admission-token-v1        # holds token
          key: token
          mountPath: /var/run/secrets/stellwerk/deployment-admission/core-bearer-token
iam:
  configurationProfiles:
    deploymentAdmission:
      secretFiles:
        - name: deployment-admission-token
          secretName: admission-token-v1
          key: token
          mountPath: /var/run/secrets/stellwerk/deployment-admission/token
```

Generate the signing key with `openssl genpkey -algorithm ed25519` and the
token as shown under [Rotate](#rotate). Use a new Secret name for a new value:
the files are `subPath` mounts, so a changed Secret reaches the pods only when
they restart, and a new name restarts them. The older generated values of
`platform-orchestrator-secrets` (NATS token, Runner token salt, gateway
receipt key, SSO state secret, admin token) have the same limitation under
such renderers.

## Choices

**Your own admission principal.** If you created a principal through the API
for an earlier chart, remove its UUID and token Secret from your values: the
chart then provisions its own principal with a new token and switches Core to
the fixed UUID. Delete the old principal afterwards
(`DELETE /platform-principals/<id>`); do not reuse its token. To keep your own
principal instead, set its UUID in
`control-plane.configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_IDENTITY`,
its token Secret in the Data Plane profile, and disable
`iam.configurationProfiles.deploymentAdmission`.

**Another gateway for admission.** Without Envoy Gateway
(`global.gatewayApi.useEnvoyGateway: false`) or without an HTTPS listener
(`global.gatewayApi.backend.https: false`) the API gateway cannot carry the
token, and rendering fails until
`data-plane.configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL`
points at a gateway that authenticates it against IAM over HTTPS. The same
setting helps when pods cannot reach the public API hostname. Rendering also
fails when the Data Plane profile is on but Core's is off, or when the Data
Plane presents the token IAM provisions while IAM's profile is off.

**Your own CA.** With the `ca` issuer the chart signs with your CA, and the
Data Plane trusts it. With ACME or your own issuer the Data Plane uses the
system roots; set `data-plane.configurationProfiles.coreTrust.enabled: true`
if those do not cover your issuer and its Secret carries `ca.crt`.

**No admission.** Disabling `deploymentAdmission` in `control-plane`,
`data-plane` and `iam` restores the behaviour of chart 0.12, without native
agents.

**Retiring job Runners.** Name the operators in
`iam.config.PLATFORM_SETTINGS_WRITERS` (existing IAM users only), hand every
Environment over to an agent, then retire job Runners in the Console
(Administration > Job Runners).
Do not hand over Environments while components run mixed versions.
