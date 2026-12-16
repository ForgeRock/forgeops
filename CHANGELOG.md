RELEASE=2026.4.0

# Release Notes

## Kustomize deprecation

Support for Kustomize-based deployments is deprecated. Users should migrate to Helm chart-based deployments.
You can use the <a href="how-tos/migrate-kustomize-to-helm.md">Migrate Kustomize to Helm</a> guide in the ForgeOps repository.

Deprecated in: 2026.3.2

Expected removal: 12 months after 2026.3.2 release

## dsbackup cloud storage plugin deprecation

The PingDS third-party cloud storage integration used by `s3://`, `az://`, and
`gs://` backup locations (the `cloud-storage-credentials` secret flow) is
deprecated, following its deprecation in PingDS 8.1. PingDS plans to remove it
in 9.0. The DS runtime scripts now log a warning when a cloud URI backup
location is configured. Mount your cloud storage into the DS pods instead and
use the mount path as the backup location — see the <a
href="how-tos/configuring-ds-cloud-storage-backups.md">DS cloud storage
backups guide</a>.

ForgeOps supports the last three PingDS major/minor versions (currently 7.5,
8.0, and 8.1; 8.0, 8.1, and 9.0 once PingDS 9.0 is released). The cloud URI
backup locations keep working with PingDS 7.5 through 8.x. For PingDS 9.0 and
later, the built-in dsbackup cloud support is no longer available: the plugins
are not included in those releases, so cloud URI backup locations stop working
and the mounted cloud storage flow is required.

Deprecated in: 2026.4.0

Expected removal: with PingDS 9.0

## New Features/Updated functionality

### How-to for enabling the optional legacy IDM admin UI

Learn how to enable the optional legacy IDM admin UI as a separate pod for IDM 8.1.0 and later Helm deployments in <a href="how-tos/enabling-idm-admin-ui.md">this guide</a>.

### `openidm.external.rest.hostnameVerifier`

The default value has changed.  

### Mount cloud storage into the DS pods for dsbackup backups and restores

The `ds_idrepo` and `ds_cts` workload values now accept `backupVolume` and
`backupVolumeMount`, letting you mount a cloud storage bucket into the DS pods
with the managed Kubernetes CSI drivers (GCSFuse on GKE, Mountpoint for Amazon
S3 on EKS, Blob CSI on AKS, or any other CSI volume). `dsbackup` then uses the
mount path as a plain local backup location for both scheduled backups
(`bin/ds-backup.sh` with `BACKUP_DIRECTORY_*` set to the mount path) and
auto-restore (`ds_restore.backupLocation`). Mount-based cloud backups need no
`cloud-storage-credentials` secret — access is provided by the mount. Per-cloud
recipes are in the <a
href="how-tos/configuring-ds-cloud-storage-backups.md">DS cloud storage backups
guide</a>.  

### Delete option for the prereqs command

`forgeops prereqs --delete` uninstalls the ForgeOps prerequisites (cert-manager, ingress, secrets), removing their Helm releases, namespaces, and CRDs so they can be cleanly reinstalled.

### New secret-agent version

The secret-agent has been patched for security vulnerabilities, and v1.2.14 has
been released.

### New forgeops realm command

Realms are a complicated configuration task, and this new command streamlines
the process for users. More information on using the command can be found in <a
href="how-tos/configuring-realms.md">this guide</a>.

### RCS registers with IDM automatically

When the identity-platform and rcs charts deploy to the same namespace, IDM registers the RCS
out of the box — no manual steps. An optional sample LDAP provisioner
(`platform.rcs.provisioner.enabled`) exposes the deployment's own DS idrepo userstore through
the RCS, giving the admin UI a working connectors entry and a base for sync setup. Stale
registration files are cleaned up on restart when the RCS wiring is off; deployer-supplied
connector configs are left alone.

### ping-gateway ingress forwards the full path (no rewrite-target)

The `ig` ingress now uses a plain `Prefix` path and no longer sets `rewrite-target`: the IG
image strips the `/ig` prefix itself, so ingress controllers that ignore nginx rewrite
annotations work unchanged. `/igadmin` keeps its previous regex + rewrite behavior on a separate
`ig-admin` ingress. If you override `ig.ingress.annotations` yourself, do not set
`rewrite-target`, or requests will be double-prefixed.

### Enabling AI Agents by default in Helm and Kustomize

Previously, only new Helm environments were configured with AI Agents enabled
by default. Now, the Helm chart has them enabled by default and the Kustomize
base has them enabled.

To disable them in Helm, use `forgeops env -e my-env --ai-disable`.

To disable them in Kustomize, you need to create a patch to remove the
`AM_OAUTH2_AIAGENTS_ENABLED` and `ENABLE_AI_AGENTS` env vars from the
platform-config ConfigMap.

For a walkthrough of enabling, disabling, and using AI agents in a ForgeOps
deployment, see <a href="how-tos/ai-agents.md">this guide</a>.

### ClusterRoles converted to Roles

Previously, some jobs needed a ClusterRole to execute their functions. That has
since changed, and now they are namespace scoped Roles instead. This requires
deleting the old RoleBindings for these ClusterRoles since they aren't allowed
to be updated. A new pre-upgrade Helm hook has been added that deletes the
RoleBindings prior to the upgrade which creates the plain Role. Also, the Roles
are now just named as defined in values.yaml and the addNSToRole flag has been
removed.

## Removed Features

### Removed flags for base-generate.sh

The Kustomize base used to be generated from the Helm chart with
base-generate.sh. The following flags have been removed from the Helm charts.

* platform.base_generate
* keystore_create.force

## Bugfixes

### Amster command now honors bare config-profile names

Providing a bare config profile name to `forgeops amster` did not properly
resolve the path to the config profile. Now, providing just the name of the
config profile properly resolves the path to
`docker/amster/config-profiles/PROFILE_NAME`.

### idm-admin-ui doesn't start with security features

The idm-admin-ui previously listened on port 80 which doesn't work with the
security features enabled. The port has been changed to 8080, and the image was
rebuilt to listen on that port. As part of the upgrade, you need to use
`forgeops image` to select the latest image for idm-admin-ui.

### DS upgrade no longer crash-loops in add-schema when the instance schema lags the binary

On an upgrade with existing data, `add-schema` created `fr-idm-reference-6..10` indexes for
attribute types the persisted instance schema does not define, and `rebuild-index` failed to
decode them, leaving the pod crash-looping. Each attribute is now gated on its presence in the
schema the instance loads, so a schema-lagged upgrade completes and the missing indexes are
created later when the schema catches up. Index configs left behind by the earlier build are
pruned on the first boot of the fixed image; no manual recovery is needed.

### identity-platform amster job no longer mounts the import tarball inside the config directory

The optional `amster-config` ConfigMap's tarball was subPath-mounted at
`/opt/amster/config/amster-import.tar.gz`. When the ConfigMap is absent,
kubelet materialises the missing subPath target's parent directory —
`/opt/amster/config` — as root-owned (`root:root` 0755), and the job's
non-root runtime uid can then not write anything into it: applying the
staged config profile failed with `Permission denied`. The tarball
is now mounted at a neutral path (`/amster-import`) and the init
container copies it into `/opt/amster/config` before the import, so the
ConfigMap's content wins over the image's own config — the same
precedence the in-place mount's extraction had (import.sh extracts the
tarball at import time, overwriting).

### identity-platform keystore secret replaced when stale after a failed install

keystore-create could leave a stale keystore secret after a failed atomic install,  
causing password-mismatch failures. On INSTALL, the init container tests existing  
secrets with the current password, keeping valid ones and replacing invalid ones.  
On UPGRADE, it preserves the secret to avoid silently regenerating JWT-signing and  
IDM keys; operators can opt into replacement with `keystore_create.config.secret.replace: true`.  
Secret creation is now atomic, preventing failed creates from leaving the namespace without  
a secret. The fix applies to Helm only; the deprecated Kustomize overlay retains the old behavior.

### DS init no longer logs add-schema errors on ds-cts

The DS entrypoint ran the per-pod `add-schema` script unconditionally, logging
`No such file or directory` on every ds-cts boot. The add-schema script ships for ds-idrepo only; the call
is now guarded.

### DS snapshot cron job works on busybox and releases cloned PVCs

`snapshot.sh` used GNU-date-only invocations and a redirection instead of a comparison
(`[ $# > 0 ]`), so on the busybox cronjob image the purge loop was broken. The script now
detects the date implementation and parses the documented relative expressions
(`last day`, `last hour`, `-10 min`) on busybox. The backup job is also deleted after a
successful snapshot so the cloned PVC is released.

### rcs chart hardening

* The StatefulSet now sets `serviceName` (required before Kubernetes 1.34, and what provides
  per-pod DNS)
* Secret volumes are readable by the non-root runtime uid (mode 0444)
* The NetworkPolicy uses the chart's own selector, admits same-namespace consumers alongside
  `remoteIps`, and allows DNS over TCP
* A `checksum/config` annotation rolls the pods when the rendered config changes
* `RCS_KEY` is JSON-escaped before being written into IDM's registration config
* `capabilities.drop` uses Kubernetes' `ALL` token instead of the invalid `All`
* The chart-publish workflow can no longer publish the placeholder-versioned platform charts or
  a broken chart from an unreadable version header

### podSecurityContext without runAsUser no longer runs pods as root

A `podSecurityContext` override that omitted `runAsUser` (or set it to null) coerced to
`runAsUser: 0` on idm, ds-cts, and ds-idrepo. Absent values now leave the field unset so the
image's `USER` applies.

### UI preStop hook uses the correct nginx binary path

The UI deployments' preStop hook invoked `/usr/bin/nginx`, which does not exist in the
unprivileged nginx image. It now invokes `/usr/sbin/nginx`, so pods drain correctly.
