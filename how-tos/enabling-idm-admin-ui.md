# Enabling the legacy IDM admin UI in Helm

You can optionally restore the IDM admin UI in a ForgeOps deployment as a
**separate nginx pod** for **IDM 8.1.0 and later**. The legacy UI was deprecated
and removed in IDM 8.1.0. This feature applies to **Helm deployments only**, not
Kustomize deployments or older IDM versions.

## Prerequisites

- An **IDM 8.1.0 or later** image for your deployment.
- A Kubernetes cluster configured for ForgeOps and an ingress host that resolves
  to the deployment.

In these examples, replace `my-env`, `my-env.example.com`, and `my-ns`
with your environment name, FQDN, and namespace.

## Enable the optional UI

Create or update the Helm environment:

**Create**:

```bash
./bin/forgeops env -e my-env \
  --fqdn my-env.example.com \
  --issuer my-issuer \
  --idm-admin-ui-enable
```

**Update**:

```bash
./bin/forgeops env -e my-env --idm-admin-ui-enable
```

This sets `idm_admin_ui.enabled: true` in `helm/my-env/values.yaml`. The chart
creates an `idm-admin-ui` deployment and service and adds `/admin` and `/api`
routes to the `idm` ingress. The `/admin` route serves the legacy UI; `/api`
provides its API path.

## Select matching IDM and UI images

Select a published release with IDM 8.1.0 or later. For example:

```bash
./bin/forgeops image -e my-env --release 8.1.1 platform
```

For releases at or above IDM 8.1.0, this also sets the optional UI's image
information. The selected timestamped image tags can differ between IDM and
its UI while remaining part of the same release. An excerpt of a valid matching
configuration looks like this:

```yaml
idm:
  image:
    tag: 8.1.1
idm_admin_ui:
  enabled: true
  image:
    tag: 8.1.1
```

Do not select this optional UI for IDM versions earlier than 8.1.0.

## Render and deploy with Helm

Use a published `identity-platform` chart, setting `--version` to the ForgeOps
release for your deployment. Check the generated deployment and ingress before
deploying:

```bash
helm template identity-platform identity-platform \
  --repo https://ForgeRock.github.io/forgeops/ \
  --version 2026.4.0 \
  --namespace my-ns \
  --values helm/my-env/values.yaml \
  --show-only templates/idm-admin-ui-deployment.yaml \
  --show-only templates/idm-ingress.yaml
```

The render should include the `idm-admin-ui` deployment and route `/admin` and
`/api` to the `idm-admin-ui` service. Deploy or update the platform with Helm:

```bash
helm upgrade --install identity-platform identity-platform \
  --repo https://ForgeRock.github.io/forgeops/ \
  --version 2026.4.0 \
  --namespace my-ns \
  --values helm/my-env/values.yaml
```

## Verify the UI

Wait for the optional pod, and inspect the generated ingress:

```bash
kubectl -n my-ns rollout status deployment/idm-admin-ui --timeout=10m
kubectl -n my-ns get ingress idm
```

Open `https://my-env.example.com/admin` and sign in with an account
that has the required IDM administration privileges.

For IDM 8.1.0 and later, the legacy UI's API URL path is **`/api`**, not
`/openidm/api`. Any configuration using this UI's API endpoint must therefore
use `https://my-env.example.com/api`. The separate `/openidm` platform
API routes remain in place.
