#!/usr/bin/env bash
# Simple script to schedule PingDS backups

# BACKUP_DIRECTORY_* below support two location styles:
#
# 1. MOUNTED CLOUD STORAGE (recommended)
#    Mount a cloud storage bucket into the DS pods via the cloud CSI driver
#    (GCSFuse on GKE, Mountpoint for Amazon S3 on EKS, Blob CSI on AKS), using
#    the ds_idrepo.backupVolume / ds_cts.backupVolume chart values together
#    with ds_restore.backupLocation. See
#    how-tos/configuring-ds-cloud-storage-backups.md. Then set BACKUP_DIRECTORY_*
#    to the mount path (e.g. /var/ds-backup). The mount provides access, so no
#    cloud-storage-credentials secret is needed.
#
# 2. CLOUD URIs (deprecated)
#    s3://bucket/path | az://container/path | gs://bucket/path, via the dsbackup
#    third-party cloud storage plugins. Deprecated in PingDS 8.1 and scheduled
#    for removal in PingDS 9.0. These URIs keep working with PingDS 7.5
#    through 8.x; for PingDS 9.0 and later the built-in dsbackup cloud support
#    is no longer available and cloud URI backup locations stop working.
#    Requires the cloud-storage-credentials secret:
#
# Creating cloud storage credentials:
# In order to enable cloud storage, the user must create a secret with the appropriate credentials.
# To achieve this, you can edit and run the following commands on your command line.
## For AWS deployments, use:
# kubectl create secret generic cloud-storage-credentials --from-literal=AWS_ACCESS_KEY_ID=CHANGEME_key --from-literal=AWS_SECRET_ACCESS_KEY=CHANGEME_secret
## For Google Cloud deployments, use:
# kubectl create secret generic cloud-storage-credentials --from-file=GOOGLE_CREDENTIALS_JSON=CHANGEME_PATH.json
## For Azure deployments, use:
# kubectl create secret generic cloud-storage-credentials --from-literal=AZURE_STORAGE_ACCOUNT_NAME="CHANGEME_storageAcctName" --from-literal=AZURE_ACCOUNT_KEY="CHANGEME_storageAcctKey" --dry-run=client -o yaml > ./kustomize/base/ds/base/cloud-storage-credentials.yaml
## Note : You may want to run the command above before running "forgeops install" or restart the PingDS pods to pick up the updated secret if the ds pods are already running.

## CONFIGURE DSBACKUP PROPERTIES IN THE SECTION BELOW ONLY
#######################################################################################

# HOSTS
#  - CTS    : consists of loadbalanced pods so use any available pod for backups. (e.g HOSTS="ds-cts-0" or HOSTS="ds-idrepo-2,ds-cts-0")
#  - IDREPO : ds-idrepo-0 is the primary server so use the largest available pod for backups as it won't impact live traffic. (e.g HOSTS="ds-idrepo-2" or HOSTS="ds-idrepo-2,ds-cts-0")
HOSTS="ds-idrepo-2"

### IDREPO SCHEDULE ###
# Cron schedule for backup task to run
BACKUP_SCHEDULE_IDREPO="*/30 * * * *"
# BACKUP_DIRECTORY can be set to an existing directory on the pod, a directory
# backed by a mounted cloud storage bucket (recommended), or a pre-existing cloud storage bucket:
#   Mount/Pod:     /path
#   Cloud Storage: s3://bucket/path | az://container/path | gs://bucket/path (deprecated)
BACKUP_DIRECTORY_IDREPO=""
# Backends to backup.
BACKENDS_IDREPO="amIdentityStore,cfgStore,idmRepo"
# Name of task on PingDS pod. Change if configuring multiple backup schedules.
TASK_NAME_IDREPO="recurringBackupTask"

### CTS SCHEDULE ###
# Cron schedule for backup task to run
BACKUP_SCHEDULE_CTS="*/30 * * * *"
# BACKUP_DIRECTORY can be set to an existing directory on the pod, a directory
# backed by a mounted cloud storage bucket (recommended), or a pre-existing cloud storage bucket:
# Mount/Pod:     /path
# Cloud Storage: s3://bucket/path | az://container/path | gs://bucket/path (deprecated)
BACKUP_DIRECTORY_CTS=""
# Backend to backup
BACKENDS_CTS="amCts"
# Name of task on DS pod. Change if configuring multiple backup schedules.
TASK_NAME_CTS="recurringBackupTask"

#######################################################################################

# Check that the correct arguments have been provided
if [ -z "$1" ] || ! [[ $1 =~ ^(create|cancel)$ ]]; then
    echo "Usage: $0 [create|cancel]"
    exit 0
fi

# Get PingDS version
ds_version=$(kubectl exec ds-idrepo-0 -- /opt/opendj/bin/dsconfig --version)
major_version=$(printf $ds_version| awk -F' ' '{print $1}'| cut -d'.' -f1)
echo "DS server version: ${ds_version}"

# Convert comma separated values to array
pods=($(echo "$HOSTS" | awk '{split($0,arr,",")} {for (i in arr) {print arr[i]}}'))

if [ -z "${pods}" ]; then
    echo "No PingDS hosts provided. No backups were scheduled."
    exit 1
fi
echo "Targeting pods: ${pods[@]}"

# Probe the first targeted pod, so a CTS-only HOSTS list is not aborted by an
# unrelated ds-idrepo-0 check.
probe_pod="${pods[0]}"
echo "Verifying the runtime script directory on ${probe_pod}"
# The probe runs under the pod's /bin/sh, not bash: the Alpine DS image ships
# busybox ash only.
SCHEDULE_BACKUP_SCRIPT="/opt/opendj/runtime-scripts/schedule-backup.sh"
kubectl exec "${probe_pod}" -- sh -c "test -f ${SCHEDULE_BACKUP_SCRIPT}" || {
    echo "ERROR: ${SCHEDULE_BACKUP_SCRIPT} not found in ${probe_pod}"
    exit 1
}

# Loop through pods and carry out dsbackup task
for pod in "${pods[@]}"
do
    if [[ "${pod}" = "ds-idrepo"* ]]; then
        BACKUP_SCHEDULE="${BACKUP_SCHEDULE_IDREPO}"
        BACKUP_DIRECTORY="${BACKUP_DIRECTORY_IDREPO}"
        if [[ -z $BACKUP_DIRECTORY ]]; then
            echo "Please provide value for BACKUP_DIRECTORY_IDREPO"
            exit 1
        fi 
        TASK_NAME="${TASK_NAME_IDREPO}"
        BACKENDS="${BACKENDS_IDREPO}"
    else
        BACKUP_SCHEDULE="${BACKUP_SCHEDULE_CTS}"
        BACKUP_DIRECTORY="${BACKUP_DIRECTORY_CTS}"
        if [[ -z $BACKUP_DIRECTORY ]]; then
            echo "Please provide value for BACKUP_DIRECTORY_CTS"
            exit 1
        fi 
        TASK_NAME="${TASK_NAME_CTS}"
        BACKENDS="${BACKENDS_CTS}"
    fi

    case $1 in
        create )
            echo "scheduling backup schedule $BACKUP_SCHEDULE for pod: $pod"
            # sh -c, not bash -c: the Alpine DS image has no bash (see the
            # probe above); the env-assignment form is POSIX.
            kubectl exec $pod -- sh -c "BACKUP_SCHEDULE='${BACKUP_SCHEDULE}' \
                                                        TASK_NAME='${TASK_NAME}' \
                                                        BACKUP_DIRECTORY='${BACKUP_DIRECTORY}' \
                                                        BACKENDS='${BACKENDS}' \
                                                        ${SCHEDULE_BACKUP_SCRIPT}"
            ;;
        cancel )
            echo "Cancelling backup schedule: ${TASK_NAME} "
            kubectl exec $pod -- sh -c "BACKUP_SCHEDULE='${BACKUP_SCHEDULE}' \
                                                        TASK_NAME='${TASK_NAME}' \
                                                        BACKUP_DIRECTORY='${BACKUP_DIRECTORY}' \
                                                        CANCEL=TRUE \
                                                        ${SCHEDULE_BACKUP_SCRIPT}"
            ;;
        *)
          echo "Usage: $0 [create|cancel]"
          ;;
    esac   

done

 
