# How to configure DS cloud storage backups with mounted storage

## Introduction

ForgeOps DS backups with the PingDS `dsbackup` tool can target cloud storage
two ways:

1. **Mounted cloud storage (recommended).** You mount a cloud storage bucket
   into the DS pods as a filesystem using the cloud provider's CSI driver, and
   `dsbackup` treats the mount path as a plain local directory. The mount
   provides access to the bucket, so no `cloud-storage-credentials` secret is
   needed.
2. **Cloud URIs (deprecated).** `s3://bucket/path`, `az://container/path` and
   `gs://bucket/path` locations use the PingDS `dsbackup` third-party cloud
   storage plugins. These plugins are deprecated in PingDS 8.1 and are
   scheduled for removal in PingDS 9.0. The DS runtime scripts log a warning
   when a cloud URI backup location is configured.

   ForgeOps supports the last three PingDS major/minor versions (currently
   7.5, 8.0, and 8.1; 8.0, 8.1, and 9.0 once PingDS 9.0 is released). The
   cloud URI backup locations keep working with PingDS 7.5 through 8.x. For
   PingDS 9.0 and later, the built-in dsbackup cloud support is no longer
   available: the plugins are not included in those releases, so cloud URI
   backup locations stop working and the mounted cloud storage flow described
   in this guide is required.

This guide covers the mounted approach on GKE, EKS, and AKS, including chart
configuration, scheduling backups, restore and disaster recovery, and
migrating from the legacy cloud URI flow.

This is a Helm-only workflow. Kustomize-based deployments are deprecated; see
the <a href="migrate-kustomize-to-helm.md">Migrate Kustomize to Helm</a>
guide.

## How it works

A single volume you declare in the chart is mounted into **both** DS
containers that need it:

- the **init container**, which runs `init-and-restore.sh` (auto-restore on
  pod startup), and
- the **main `ds` container**, where the `dsbackup` recurring task writes
  scheduled backups.

`dsbackup` writes backups to `<mountPath>/<pod-name>/`, so all replicas can
share one bucket without colliding.

You point the backup tooling at the mount path in two places, which must be
set to the same path:

- `ds_restore.backupLocation` in your Helm values (used by auto-restore), and
- `BACKUP_DIRECTORY_IDREPO` / `BACKUP_DIRECTORY_CTS` in `bin/ds-backup.sh`
  (used by scheduled backups).

The recommended convention is `/var/ds-backup`, but any path that does not
clash with the chart's existing mounts works — the scripts treat the path
opaquely.

## Prerequisites

### All clouds

- The `identity-platform` Helm chart deployment, and the ForgeOps `bin/`
  scripts on your path or working directory.
- A cloud storage bucket (or Azure container) dedicated to DS backups.
- The cloud's CSI driver installed and enabled on the cluster (see below).
- IAM in place so the cluster's nodes can access the bucket, using the
  cloud's workload identity mechanism (GKE Workload Identity, EKS IRSA, AKS
  Workload Identity) or storage-account keys on AKS.

### GKE

- The **GCSFuse CSI driver** (`gcsfuse.csi.storage.gke.io`). On recent GKE
  versions it is enabled by default; otherwise enable it as an add-on.
- **GKE 1.29.3-gke.1093000 or later.** From this version the driver injects
  its `gke-gcsfuse-sidecar` as a Kubernetes native sidecar (an init container
  with `restartPolicy: Always`), which is what makes the mount usable from
  the DS init container's auto-restore. On older clusters the sidecar starts
  only after the init containers finish, so the auto-restore init container
  hangs on a mount that never appears and the pod stays in `Init:0/1` (see
  the [driver known issues](https://github.com/GoogleCloudPlatform/gcs-fuse-csi-driver/blob/main/docs/known-issues.md)).
- A Google service account with the `storage.objectAdmin` (or
  `storage.objectUser`) role on the backup bucket, bound to the DS pods'
  Kubernetes service account through Workload Identity.

### EKS

- The **Mountpoint for Amazon S3 CSI driver** (`s3.csi.aws.com`) installed as
  an EKS add-on.
- An IAM role with bucket read/write permissions associated with the driver
  through IRSA.
- Note: this driver does **not** support inline CSI volumes. The bucket is
  exposed through a **static PV and PVC** that you create separately (see the
  chart configuration below).
- Note: Mountpoint for S3 writes files sequentially and makes them read-only
  once complete. This is compatible with `dsbackup`'s write-then-verify
  pattern, but validate an incremental-backup cycle, not just a single full
  backup.

### AKS

- The **Blob CSI driver** (`blob.csi.azure.com`), version 1.27.0 or later for
  token-only Workload Identity mounts. Enable the AKS-managed driver when you
  create the cluster:

  ```
  az aks create --name CLUSTER --resource-group RESOURCE_GROUP \
    --enable-managed-identity --enable-oidc-issuer \
    --enable-workload-identity --enable-blob-driver
  ```

  **Existing clusters: upstream Helm fallback.** If AKS was already created
  without `--enable-blob-driver`, or the managed driver does not meet your
  version and volume requirements, you can install the open-source upstream
  driver. Pin the Helm chart version rather than deploying whatever the
  repository's `master` branch currently serves. For example, chart and app
  version `1.27.11` are available upstream:

  ```
  helm repo add blob-csi-driver \
    https://raw.githubusercontent.com/kubernetes-sigs/blob-csi-driver/master/charts
  helm repo update
  helm upgrade --install blob-csi-driver \
    blob-csi-driver/blob-csi-driver \
    --namespace kube-system --version 1.27.11
  ```

  If `--version` is omitted, Helm uses the latest compatible chart version
  advertised in the configured repository's index (after `helm repo update`),
  including that chart's packaged driver version. Use `--version` for
  reproducible installations and to ensure the selected version meets your
  requirements rather than relying on what is latest at installation time.

  **Converting an existing managed installation to upstream Helm.** Stop the
  workloads that consume Blob CSI inline volumes while preserving their data
  PVCs, then disable the AKS-managed driver:

  ```
  az aks update --name CLUSTER --resource-group RESOURCE_GROUP \
    --disable-blob-driver --yes
  ```

  `--yes` avoids an interactive CLI confirmation; it does not prove that
  removal has completed. Wait for the managed controller and node workloads to
  disappear before installing the upstream chart, and check for failed CLI or
  local extension invocations rather than assuming the driver was removed.

  Managed-driver removal can leave unowned resources that Helm cannot adopt,
  including `kube-system/ServiceAccount/csi-blob-node-sa`,
  `ClusterRole/csi-blob-node-secret-role`, and
  `ClusterRoleBinding/csi-blob-node-secret-binding`. Inspect residual objects'
  identity, ownership metadata, permissions, and purpose before remedying a
  Helm ownership conflict. Do not silently adopt unknown resources, broadly
  delete resources based on a name pattern, or assume every residual object is
  safe to remove. Preserve DS data PVCs, and use only one Blob CSI driver
  installation or management route on the cluster.

  Verify that the driver is available and supports the volume and identity
  mechanisms you intend to use:

  ```
  kubectl get csidriver blob.csi.azure.com -o yaml
  ```

  For inline Workload Identity mounts, check that `volumeLifecycleModes`
  includes `Ephemeral` and `tokenRequests` includes the audience
  `api://AzureADTokenExchange`. After installing or enabling the driver,
  repeat this check.

  The `csi-blob-node-*` pods run an `install-blobfuse-proxy` init container
  (downloads blobfuse2 per node), so first mount attempts fail with
  `driver name blob.csi.azure.com not found in the list of registered CSI
  drivers` for a minute or two and then self-resolve.
- An Azure storage account with a blob container for backups, and access from
  the driver through Workload Identity or a storage-account key (see the
  chart configuration section for the exact mechanism — for inline CSI
  volumes the account key is passed via `volumeAttributes.secretName`, not
  `nodeStageSecretRef`).

## Chart configuration

Add the single volume and its mount to the `ds_idrepo` (and, if you back up CTS,
`ds_cts`) blocks in your Helm values, and set `ds_restore` for auto-restore.
One volume per workload: all pods share it (each writes a `<pod-name>`
subdirectory), and the backup/restore scripts accept only one location, so
additional volumes would never be read.

If `ds_restore.autoRestore` is true, **every** workload whose pod names appear
in `ds_restore.backupHosts` must have the `backupVolumeMount`. A workload
without the mount cannot reach the backup path; its init container silently
finds no backup and the pod starts with an empty directory — no error is
raised.

### GKE — inline CSI volume

**Setup: bucket, workload identity, and access**

1. Enable the GCSFuse CSI driver add-on on the cluster (cluster-owner task):

   ```
   gcloud container clusters update CLUSTER \
     --region REGION --project PROJECT \
     --update-addons GcsFuseCsiDriver=ENABLED
   ```

   Verify with `kubectl get csidrivers | grep gcsfuse`. Workload Identity must
   be enabled on the cluster and node pools
   (`workloadMetadataConfig: mode: GKE_METADATA`).

2. Create a dedicated Google service account and the bucket, and grant the
   service account access to the bucket:

   ```
   gcloud storage buckets create gs://my-ds-backup-bucket \
     --location=REGION --uniform-bucket-level-access

   gcloud iam service-accounts create ds-backup-wi --project PROJECT

   gcloud storage buckets add-iam-policy-binding gs://my-ds-backup-bucket \
     --member "serviceAccount:ds-backup-wi@PROJECT.iam.gserviceaccount.com" \
     --role roles/storage.objectAdmin
   ```

3. Bind the Google service account to the Kubernetes service account that the
   DS pods run as. The binding is scoped to one namespace and one Kubernetes
   service account name, so run it after you know both. With the chart's
   `serviceAccount.create: true` and `serviceAccount.name: ds-backup`, in
   namespace `my-namespace`:

   ```
   gcloud iam service-accounts add-iam-policy-binding \
     ds-backup-wi@PROJECT.iam.gserviceaccount.com \
     --role roles/iam.workloadIdentityUser \
     --member "serviceAccount:PROJECT.svc.id.goog[my-namespace/ds-backup]"
   ```

4. Have the chart create an annotated Kubernetes service account. Do not
   annotate the `default` service account: every pod in the namespace runs as
   `default`, so that would grant the backup-bucket identity to all of them.
   The annotation is what tells the GCSFuse driver which Google identity to
   use for the mount — no `nodeStageSecretRef`, no credentials secret:

   ```yaml
   serviceAccount:
     create: true
     name: ds-backup
     annotations:
       iam.gke.io/gcp-service-account: ds-backup-wi@PROJECT.iam.gserviceaccount.com
   ```

   Note this chart-wide service account applies to all pods in the release;
   in a dedicated namespace that is normally acceptable.

5. Add the `gke-gcsfuse/volumes: "true"` pod annotation to the DS workloads.
   The driver injects its `gke-gcsfuse-sidecar` container only into pods
   carrying this annotation; without it, volume mounts fail with
   `failed to find the sidecar container in Pod spec` and the pods never
   leave the init phase. The chart's `podAnnotations` values key sets it:

   ```yaml
   ds_idrepo:
     podAnnotations:
       gke-gcsfuse/volumes: "true"

   ds_cts:
     podAnnotations:
       gke-gcsfuse/volumes: "true"
   ```

**Chart values**

```yaml
ds_idrepo:
  podAnnotations:
    gke-gcsfuse/volumes: "true"
  backupVolume:
    name: ds-cloud-storage
    csi:
      driver: gcsfuse.csi.storage.gke.io
      volumeAttributes:
        bucketName: my-ds-backup-bucket
        mountOptions: implicit-dirs
  backupVolumeMount:
    name: ds-cloud-storage
    mountPath: /var/ds-backup

ds_cts:
  podAnnotations:
    gke-gcsfuse/volumes: "true"
  backupVolume:
    name: ds-cloud-storage
    csi:
      driver: gcsfuse.csi.storage.gke.io
      volumeAttributes:
        bucketName: my-ds-backup-bucket
        mountOptions: implicit-dirs
  backupVolumeMount:
    name: ds-cloud-storage
    mountPath: /var/ds-backup

ds_restore:
  autoRestore: true
  backupLocation: /var/ds-backup
  backupHosts: "ds-idrepo-2,ds-cts-0"
```

### EKS — static PV and PVC

**Setup: bucket, IRSA, and access**

1. Install the Mountpoint for Amazon S3 CSI driver as an EKS add-on
   (cluster-owner task):

   ```
   aws eks create-addon --cluster-name CLUSTER \
     --addon-name aws-mountpoint-s3-csi-driver \
     --region REGION
   ```

2. Create the bucket and an IAM role with bucket permissions. Mountpoint for
   S3 resolves credentials through the pod's IRSA role, so associate the IAM
   role with the Kubernetes service account the DS pods run as (the same
   `serviceAccount.create/name/annotations` mechanism as the GKE example,
   with the `eks.amazonaws.com/role-arn` annotation), and scope the policy to
   the backup bucket:

   ```
   aws s3api create-bucket --bucket my-ds-backup-bucket --region REGION
   ```

   Attach a bucket-scoped policy to the role with the permissions Mountpoint
   requires, for example:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": [
           "s3:PutObject", "s3:GetObject", "s3:AbortMultipartUpload",
           "s3:DeleteObject",
           "s3:ListBucket", "s3:ListBucketMultipartUploads",
           "s3:ListMultipartUploadParts"
         ],
         "Resource": [
           "arn:aws:s3:::my-ds-backup-bucket",
           "arn:aws:s3:::my-ds-backup-bucket/*"
         ]
       }
     ]
   }
   ```

   Follow the Mountpoint for Amazon S3 CSI driver documentation for the exact
   IRSA trust-policy shape and the authoritative permissions list.

   Note: the per-mount Mountpoint Pod authenticates with the **node instance
   role** by default (a mount failure's error names the assumed role), so the
   policy may need to be attached to the worker-node role as well as — or
   instead of — the pod's IRSA role. After any IAM change, restart the pods
   mounting the bucket: the driver's STS credentials are minted at mount time
   and cached, so policy edits do not reach existing mounts. The real error
   for a failed mount is in the per-mount pod's log:
   `kubectl logs -n mount-s3 mp-xxxx --previous`.

3. Because the driver has no inline-volume support, create a static PV and
   PVC for the bucket. Note the PV carries the bucket name in **both**
   `csi.volumeHandle` and `csi.volumeAttributes.bucketName` — the driver
   reads the attribute, and a PV with only `volumeHandle` fails every mount
   with `Bucket name not provided`.

   Set `region BUCKET_REGION` in the PV's `mountOptions`, replacing
   `BUCKET_REGION` with the bucket's actual AWS Region. This is separate from
   `csi.volumeAttributes.bucketName`, which contains only the bucket name.
   Setting the region explicitly avoids a wrong-region error when Mountpoint's
   initial region differs from the bucket's region, such as when the cluster
   and bucket are in different regions:

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: ds-backup-s3
spec:
  capacity:
    storage: 10Gi
  accessModes:
    - ReadWriteMany
  mountOptions:
    - allow-delete
    - region BUCKET_REGION
  csi:
    driver: s3.csi.aws.com
    volumeHandle: my-ds-backup-bucket
    volumeAttributes:
      bucketName: my-ds-backup-bucket
    # To mount a subpath in the bucket instead of the bucket root:
    # volumeHandle: my-ds-backup-bucket/backup-subdir
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: ds-backup-s3
spec:
  accessModes:
    - ReadWriteMany
  storageClassName: ""
  volumeName: ds-backup-s3
  resources:
    requests:
      storage: 10Gi
```

**Chart values**

Reference the PVC in the chart values:

```yaml
ds_idrepo:
  # The Mountpoint Pod derives the mount's --uid/--gid from the pod's
  # securityContext. Set fsGroup to the DS group so the mount is writable
  # by the DS process; with no fsGroup the driver passes gid 0, which the
  # Mountpoint binary rejects ("invalid value '0' for '--gid <GID>'"),
  # failing every mount.
  podSecurityContext:
    runAsUser: 11111
    fsGroup: 11111
  backupVolume:
    name: ds-cloud-storage
    persistentVolumeClaim:
      claimName: ds-backup-s3
  backupVolumeMount:
    name: ds-cloud-storage
    mountPath: /var/ds-backup
```

(Repeat for `ds_cts`, and set the `ds_restore` block as in the GKE
example.)

### AKS — inline CSI volume

**Setup: storage account, container, and access**

1. Enable the AKS-managed Blob CSI driver with `--enable-blob-driver` when
   creating the cluster. For an existing cluster created without it, use the
   pinned upstream Helm installation in the prerequisites above. Verify the
   driver's version, `Ephemeral` support, and Workload Identity token audience
   as described there.

2. Create a storage account and blob container:

   ```
   az storage account create --name mydsbackupstore \
     --resource-group my-rg --location REGION

   az storage container create --account-name mydsbackupstore \
     --name my-ds-backup-container --auth-mode login
   ```

   `--auth-mode login` prevents Azure CLI from discovering an account key for
   this data-plane operation. The signed-in identity needs container-creation
   permission, such as `Storage Blob Data Owner`, in addition to storage-account
   management access. If that data-plane permission has not yet been granted,
   create the container with authenticated Azure Resource Manager (ARM)
   management-plane requests or infrastructure as code, then assign the required
   container-scoped data roles before data-plane operations. Keep account-key
   retrieval and use confined to the explicitly labeled storage-account-key
   route below.

3. Grant access from the cluster using workload identity (preferred) or a
   storage-account key:

   **Workload identity** — enable workload identity on the cluster (OIDC
   issuer + workload identity add-on), create a user-assigned managed
   identity with the `Storage Blob Data Contributor` role scoped to the
   container, and federate it with the Kubernetes service account the DS
   pods run as. The federated-credential subject identifies both the namespace
   and service account, in the form
   `system:serviceaccount:NAMESPACE:SERVICE_ACCOUNT`. Create a separate
   federated credential for the same service-account name in each namespace
   before starting DS there, including a fresh restore namespace. Annotate the
   chart service account with
   `azure.workload.identity/client-id: <managed-identity-client-id>` (same
   `serviceAccount.create/name/annotations` mechanism as the GKE example)
   and add the `azure.workload.identity/use: "true"` label to the DS pods.
   For token-only inline mounts, set `clientID` to the managed identity's
   client ID and `mountWithWorkloadIdentityToken: "true"` in the volume
   attributes. Do not use `secretName`, an account key, or the legacy
   `cloud-storage-credentials` secret for this route.

   **Storage-account key** — for an *inline* CSI volume the
   kubelet does not send `nodeStageSecretRef`, so the driver resolves the
   credentials itself from a Kubernetes secret named in the volume
   attributes. The secret must be named in the volume attributes via
   `secretName` and live in the **pod's namespace**, holding
   `azurestorageaccountname` and `azurestorageaccountkey`:

   ```
   az storage account keys list \
     --account-name mydsbackupstore --resource-group my-rg \
     --query "[0].value" -o tsv

   kubectl create secret generic azure-blob-mount-secret \
     --from-literal=azurestorageaccountname=mydsbackupstore \
     --from-literal=azurestorageaccountkey=KEY -n my-namespace
   ```

**Chart values** (storage-account key route)

```yaml
ds_idrepo:
  podSecurityContext:
    runAsUser: 11111
    fsGroup: 11111  # kubelet applies this to the staged blob mount so the DS
                    # process (uid 11111) can read/write backup files
  backupVolume:
    name: ds-cloud-storage
    csi:
      driver: blob.csi.azure.com
      volumeAttributes:
        # Required for inline volumes: selects the driver's ephemeral-volume
        # credential path. Without it the mount fails with
        # "config error in azstorage [account name not provided]".
        csi.storage.k8s.io/ephemeral: "true"
        secretName: azure-blob-mount-secret
        # Lets non-root users access the mount (FUSE defaults to the
        # mounting user only, so uid 11111 otherwise gets Permission
        # denied). Note the driver BLOCKS --umask for ephemeral volumes.
        mountOptions: "-o allow_other"
        containerName: my-ds-backup-container
  backupVolumeMount:
    name: ds-cloud-storage
    mountPath: /var/ds-backup
```

(Repeat the volume and mount for `ds_cts`, and set the `ds_restore` block as
in the GKE example.)

**Chart values** (token-only Workload Identity route)

```yaml
serviceAccount:
  create: true
  name: ds-backup
  annotations:
    azure.workload.identity/client-id: MANAGED_IDENTITY_CLIENT_ID

ds_idrepo: &ds_backup
  podLabels:
    azure.workload.identity/use: "true"
  podSecurityContext:
    runAsUser: 11111
    fsGroup: 11111
  backupVolume:
    name: ds-cloud-storage
    csi:
      driver: blob.csi.azure.com
      volumeAttributes:
        csi.storage.k8s.io/ephemeral: "true"
        storageAccount: mydsbackupstore
        resourceGroup: my-rg
        containerName: my-ds-backup-container
        protocol: fuse2
        clientID: MANAGED_IDENTITY_CLIENT_ID
        mountWithWorkloadIdentityToken: "true"
        mountOptions: "-o allow_other"
  backupVolumeMount:
    name: ds-cloud-storage
    mountPath: /var/ds-backup

ds_cts: *ds_backup

ds_restore:
  autoRestore: true  # Set this only in the fresh restore deployment.
  backupLocation: /var/ds-backup
  backupHosts: "ds-idrepo-2,ds-cts-0"
```

This route uses projected Workload Identity tokens; it does not use a mount
secret, storage-account key, or `cloud-storage-credentials`. Create the exact
federated subject for each namespace before DS starts there. Test both write
and read access from a running DS init container, then read the same test
object from the main `ds` container for both `ds_idrepo` and `ds_cts`; a pod
spec or Ready state alone does not prove that both containers can use the
mount.

Two failure modes worth knowing (both diagnosed from the
[driver source](https://github.com/kubernetes-sigs/blob-csi-driver)):

- `mount failed ... [account name not provided]` — the volume attributes are
  missing `csi.storage.k8s.io/ephemeral: "true"` or the account identity
  attributes. For the account-key route, check `secretName` and the secret's
  namespace; for the token-only route, check `storageAccount`, `clientID`, and
  `mountWithWorkloadIdentityToken`.
- `mount option "--umask" is not allowed for ephemeral volumes` — the driver
  allowlists mount options for ephemeral volumes; use `mountOptions: "-o
  allow_other"` and rely on `fsGroup` (the driver passes `-o gid=<fsGroup>`
  automatically) for group access instead.

Do not reuse the names of volumes the chart already creates (for example
`data`, `keys`, or `secrets`) in `backupVolume`.

## Schedule backups

Edit `bin/ds-backup.sh`:

- `HOSTS` — the pod to back up from, one per stateful set (for example
  `HOSTS="ds-idrepo-2"`; add `ds-cts-0` if you back up CTS). All replicas of
  a stateful set restore from the single backup that this pod takes, so do
  not add a second pod for the same stateful set.
- `BACKUP_SCHEDULE_IDREPO` / `BACKUP_SCHEDULE_CTS` — cron schedules (default:
  on the hour and half hour).
- `BACKUP_DIRECTORY_IDREPO` / `BACKUP_DIRECTORY_CTS` — set both to the mount
  path (`/var/ds-backup`).

Then register the recurring backup task:

```
bin/ds-backup.sh create
```

Wait for the scheduled run to complete before treating direct cloud artifact
inspection as backup evidence. On AKS, use an authenticated listing such as
`az storage blob list --auth-mode login` and check that the backup's archive
and index objects are nonempty. A listing can briefly contain only a small
`.lock` file while a backup is still running; that intermediate state is not
completed-backup evidence. Independently verify the backup with `dsbackup
list --last --verify` as described under Troubleshooting below.

To cancel scheduled backups:

```
bin/ds-backup.sh cancel
```

PingDS requires backups to run more often than the replication purge delay
(three days by default); the default schedule comfortably satisfies this.

## Restore and disaster recovery

Auto-restore runs in the DS init container when a pod starts with an empty
data volume.

- **New deployment**: set `ds_restore.autoRestore: true`, `backupLocation` to
  the mount path, and `backupHosts` to the hosts that ran backups (for
  example `"ds-idrepo-2,ds-cts-0"`). On startup, each pod verifies and
  restores the newest backup for its stateful set from
  `<backupLocation>/<host>`, and disaster recovery replays replication
  history using `ds_restore.disasterRecoveryId`.
- **Existing deployment**: delete the DS PVCs and pods and let the
  StatefulSet rebuild them with auto-restore configured.
- **Single directory**: the same procedure restores one pod only, and is only
  valid if the latest backup is inside the replication purge delay.

To change the disaster recovery identity on a repeat restore, set a new
unique value for `ds_restore.disasterRecoveryId`.

DS backup files are signed and encrypted with the DS deployment's master
key pair. In ForgeOps deployments that key pair is supplied at runtime
through the `ds-master-keypair` secret (the DS deployment ID itself is
baked into the DS image at build time and is shared by every deployment of
that image, so there is no separate deployment ID to preserve). Preserve
the `ds-master-keypair` secret so that restores and disaster recovery work
after a rebuild.

This matters in practice when restoring into a **new namespace or cluster**:
each deployment generates its own `ds-master-keypair` (via cert-manager), and
`dsbackup list --last --verify` in the restore pod fails with `The server
failed to find the signing key pair ... used when the signature was created`
until the source deployment's `ds-master-keypair` secret is copied into the
target namespace **before** the DS pods initialize their data volume. Preserve
the complete `tls.key`, `tls.crt`, and `ca.crt` **data** without truncation or
regeneration (the signing key pair identity is derived from the whole key
pair), but construct a new Secret in the **destination namespace** rather than
copying the source object in full. Set the target Secret's `metadata.name` and
`metadata.namespace` explicitly, using the destination namespace rather than
the source namespace.

The transferred object must omit `ownerReferences`, source namespace and
server-owned metadata (including `uid`, `resourceVersion`, `selfLink`,
`creationTimestamp`, `deletionTimestamp`, `deletionGracePeriodSeconds`,
`generation`, and `managedFields`), and source Helm/cert-manager ownership
metadata (including `meta.helm.sh/release-name`,
`meta.helm.sh/release-namespace`, `app.kubernetes.io/managed-by`, and
certificate/issuer ownership labels or annotations). Specifically exclude the
`controller.cert-manager.io/fao` tracking label so cert-manager does not treat
the source object as its existing managed copy. Stream the three data fields
directly between the namespaces without saving or displaying their contents,
and compare SHA-256 hashes of the decoded source and target fields without
printing the key data. After the install completes, verify that all three
hashes still match. Cert-manager can later reconcile the target Certificate
and re-add its runtime `fao` tracking label; that later metadata reconciliation
is distinct from transferring the label and does not by itself indicate key
rotation. A Helm install that races
cert-manager can still reissue around the copied key, and a rotated key pair
makes every restore fail signature verification. If the pods already
initialized with the wrong key pair, delete their data PVCs and pods (after
copying the secret) so they re-initialize with the correct key pair and then
restore.

**Multi-replica restores and replication generation IDs.** A single pod per
stateful set takes the backups: `HOSTS` in `bin/ds-backup.sh` (mirrored in
`ds_restore.backupHosts` for restore) names one backup host per stateful set,
for example `ds-idrepo-2` and `ds-cts-0`. Every replica of a stateful set
auto-restores from that same backup directory (`<backupLocation>/<host>`),
so replicas come up with the same replication generation IDs even though the
disaster recovery runs independently in each pod.

If `bin/dsrepl status` still shows `BAD - DATA MISMATCH` on a base DN, check
that only one backup host is configured for the affected stateful set — with
more than one, replicas restore from backups taken at different times and
refuse to replicate with each other. Reinitialize the topology from one good
replica — the change is immediate and all base DNs return to `GOOD`:

```
kubectl exec ds-idrepo-0 -- /opt/opendj/bin/dsrepl initialize \
  --toAllServers --hostname localhost --port 4444 \
  --bindDN uid=admin --bindPassword "$ADMIN_PASSWORD" \
  --trustAll --no-prompt --baseDn dc=openidm,dc=forgerock,dc=io
```

Run `dsrepl status` afterwards and repeat for any base DN that still reports a
mismatch.

## Retention

With mounted cloud storage, `dsbackup purge` operates directly on the mount:

```
kubectl exec ds-idrepo-0 -- /opt/opendj/bin/dsbackup purge --offline \
  --backupLocation /var/ds-backup/ds-idrepo-2 --olderThan 30d
```

Backup retention is operator-managed today: schedule purges (or bucket
lifecycle rules) in line with your backup policy. Align retention with your
recovery point objectives; a purge window shorter than the replication purge
delay (three days by default) will limit how far back you can restore.

## Migrating from the legacy cloud URI flow

To move a deployment from `s3://` / `az://` / `gs://` backup locations to a
mounted bucket:

1. Set up the CSI mount as described above. You can mount **the same bucket**
   the legacy flow used, which keeps the existing per-pod backup directories
   (`<old-root>/<pod-name>`) visible at the mount path.
2. Switch `ds_restore.backupLocation` and `BACKUP_DIRECTORY_*` to the mount
   path.
3. Restart the DS pods (or cancel and re-create the backup tasks with
   `bin/ds-backup.sh cancel` then `create`).

The runtime scripts log a warning whenever a cloud URI location is used.
Plan migration before you move to PingDS 9.0 or later: PingDS 7.5 through 8.x
keep the plugins working, but for PingDS 9.0 and later the built-in dsbackup
cloud support is no longer available and cloud URI backup locations stop
working.

## Troubleshooting

- **Pod stuck in `ContainerCreating`.** A CSI volume that fails to mount
  blocks pod startup. Check events with
  `kubectl describe pod ds-idrepo-0` for mount errors, and verify the driver
  is installed, the bucket/container name is correct, and the IAM/workload
  identity or secret grants access.
- **`failed to find the sidecar container in Pod spec` (GKE).** The GCSFuse
  CSI driver only injects its sidecar into pods annotated
  `gke-gcsfuse/volumes: "true"`. Add it through `podAnnotations` on
  `ds_idrepo` and `ds_cts` (see the GKE chart values above).
- **Pod stuck in `Init:0/1` (GKE).** The cluster is older than GKE
  1.29.3-gke.1093000, so the GCSFuse sidecar is not injected as a native
  sidecar and the auto-restore init container hangs on a mount that never
  appears (see the GKE prerequisites above). Upgrade the cluster, or restore
  without the mount.
- **`Bucket name not provided` (EKS).** The static PV needs the bucket in
  `csi.volumeAttributes.bucketName`, not just `csi.volumeHandle` (see the EKS
  PV example above). PV specs are immutable: scale the DS StatefulSets to 0,
  delete the PVC and PV, and recreate the PV with the attribute.
- **`invalid value '0' for '--gid <GID>'` (EKS).** The mounting pod declares
  no `fsGroup`, so the driver passes gid 0, which the Mountpoint binary
  rejects. Set `fsGroup` in the DS `podSecurityContext` (see the EKS chart
  values above) and restart the DS pods.
- **`Wrong region (expecting ...)` (EKS).** Mountpoint's initial
  `ListObjectsV2` check used a different region from the bucket's actual
  region. Inspect the error and its causes in the per-mount pod's log with
  `kubectl logs -n mount-s3 mp-xxxx --previous`. Set `region BUCKET_REGION` in
  the static PV's `mountOptions` to the bucket's actual region. Confirm that
  region with `aws s3api get-bucket-location --bucket my-ds-backup-bucket
  --query LocationConstraint --output text`; a `None`/null result means
  `us-east-1`. After correcting the PV's mount options, recreate the PV/PVC if
  necessary as described above, then restart the DS pods to retry the mount.
- **`Failed to create S3 client` (EKS).** The Mountpoint Pod failed its initial
  S3 check — read the cause in the per-mount pod's log
  (`kubectl logs -n mount-s3 mp-xxxx --previous`). For a `Wrong region` error,
  apply the configuration above. Otherwise, check authentication: the
  Mountpoint Pod authenticates with the node instance role by default, so make
  sure the bucket policy (including `s3:DeleteObject`) is attached to that role.
  After any IAM change, restart the mounting pods — the driver's STS credentials
  are cached from mount time.
- **`config error in azstorage [account name not provided]` (AKS).** The
  inline volume attributes are missing `csi.storage.k8s.io/ephemeral: "true"`
  or the account identity attributes. On the account-key route, for inline
  Blob CSI volumes the kubelet does not pass `nodeStageSecretRef`; the driver
  reads the account name and key from the `secretName` in the volume
  attributes, so also check that secret's namespace. On the token-only route,
  check `storageAccount`, `clientID`, and `mountWithWorkloadIdentityToken`
  instead (see the AKS chart values above).
- **`mount option "--umask" is not allowed for ephemeral volumes` (AKS).**
  The Blob CSI driver allowlists the mount options an ephemeral volume may
  pass. Drop `--umask`; use `mountOptions: "-o allow_other"` and set
  `fsGroup` on the pod (the driver passes `-o gid=<fsGroup>` automatically)
  to give the DS process access.
- **`driver name blob.csi.azure.com not found in the list of registered CSI
  drivers` (AKS).** The driver is not (yet) installed, or the
  `csi-blob-node-*` pods are still running their `install-blobfuse-proxy`
  init (one-time blobfuse2 download per node, ~1–2 minutes). Check with
  `kubectl get pods -n kube-system --selector=app.kubernetes.io/instance=blob-csi-driver`.
- **`nodeStageSecretRef: field not declared in schema` (helm on k8s 1.32).**
  Helm's server-side apply cannot render that field on this Kubernetes
  version. Install with `--server-side=false` (client-side apply).
- **AM logs `Invalid Credentials` querying CTS after a cross-deployment
  restore.** Check that the chart's `ds-set-passwords` job ran to completion.
  On a pod with existing restored data, DS initialization aligns the admin and
  monitor passwords but does not replace the restored
  `uid=am-identity-bind-account`, `uid=am-config`, and `uid=openam_cts`
  passwords; a DS StatefulSet rollout restart alone therefore does not fix
  this condition. Run the chart's password-alignment job and reimport the
  target AM configuration:

  ```
  helm upgrade RELEASE CHART --namespace NAMESPACE --reuse-values \
    --set ds_set_passwords.force=true --set amster.force=true \
    --wait --timeout 15m
  ```

  Include all current values override files needed to preserve your live
  resource requests, replica counts, limits, mounts, and other target-specific
  settings; `--reuse-values` alone does not preserve out-of-band workload
  patches. Do not print the alignment job's secret-bearing output. Wait for
  both the `ds-set-passwords` and AMster jobs to complete before testing AM.
  If AM remains unhealthy, inspect the job logs and restored bind-account
  password alignment before retrying authentication.
- **Multi-replica restores show `BAD - DATA MISMATCH` in `dsrepl status`.**
  Replicas restored from different pods' backups carry divergent replication
  generation IDs. Configure a single backup pod per stateful set (`HOSTS` in
  `bin/ds-backup.sh`), then re-initialize from one good replica:
  `bin/dsrepl initialize --toAllServers --baseDn <base-dn>` (see the restore
  section above).
- **No backups appearing in the mount.** Confirm the recurring task is
  registered with `manage-tasks --summary` (the positional `list` argument is
  not supported by all PingDS releases), and that `BACKUP_DIRECTORY_*` matches
  the actual `mountPath`. For example:

  ```
  kubectl exec ds-idrepo-0 -- /opt/opendj/bin/manage-tasks --summary \
    --hostname localhost --port 4444 --bindDN uid=admin \
    --bindPassword:file /var/run/secrets/admin/dirmanager.pw \
    --trustAll --no-prompt
  ```
- **Restore not finding a backup.** Run
  `dsbackup list --last --verify --backupLocation <mountPath>/<host>` inside
  the pod to check the backup is visible and passes verification, and confirm
  `backupHosts` names hosts that actually have backups.
- **Mountpoint for Amazon S3 restrictions.** Files are write-once; a failed
  backup must not be resumed in place. Re-run the backup task if a backup
  fails partway.
- **Legacy cloud URI flow.** Verify the `cloud-storage-credentials` secret
  exists in the namespace and the credentials are valid; the deprecated
  plugins remain the only option on PingDS releases before the mounted
  storage guidance applied to your DS version.
