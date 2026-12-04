#!/bin/sh

# The DS scheduled-backup task script, shared by the Debian and Alpine image
# lines.
cd /opt/opendj
INCREMENTAL_CRON=${BACKUP_SCHEDULE:-0 * * * *}

# Set backup location whether locally or to cloud storage. Default: /opt/opendj/data/bak
if [ -z "${BACKUP_DIRECTORY}" ]; then
    echo "BACKUP_DIRECTORY must be specified. "
    echo "BACKUP_DIRECTORY can be set to: /mount/path | /local/path | s3://bucket/path | az://container/path | gs://bucket/path "
    echo "(recommended: mount a cloud bucket into the pod with a CSI driver and use its mount path;"
    echo " s3://, az:// and gs:// rely on the dsbackup cloud storage plugins, deprecated for removal in PingDS 9.0)"
    # (not "exit -1": busybox ash rejects negative exit codes)
    exit 1
else
    echo "BACKUP_DIRECTORY is set to $BACKUP_DIRECTORY"
fi

# Warn when the deprecated dsbackup cloud storage plugins are used
case "${BACKUP_DIRECTORY}" in
    s3://*|az://*|gs://* )
        echo "WARNING: s3://, az:// and gs:// backup locations use the dsbackup third-party"
        echo "cloud storage plugins, deprecated in PingDS 8.1 and scheduled for removal in"
        echo "PingDS 9.0. Preferred: mount the cloud storage into the pod with the cloud CSI"
        echo "driver and set BACKUP_DIRECTORY to the mount path. See the ForgeOps DS cloud"
        echo "backup documentation."
        ;;
esac

# Get PingDS admin password
ADMIN_PASSWORD=$(cat ${DS_UID_ADMIN_PASSWORD_FILE})

# Get task name, if task with name already running, then cancel
TASK_NAME=${TASK_NAME:-"recurringBackupTask"}
echo "Cancelling task: ${TASK_NAME} if it exists. Ignore errors if the task does not exist"
manage-tasks --cancel "${TASK_NAME}" --hostname "localhost" \
    --port 4444 --bindDN "uid=admin" \
    --bindPassword  "${ADMIN_PASSWORD}" --trustAll | grep -i "cancelled"

echo "Cancelling task operation complete"

# Exit if request was to cancel task
if [ -n "${CANCEL:-}" ]; then
    exit 0
fi

# Cloud storage backup properties
AWS_PARAMS="--storageProperty s3.keyId.env.var:AWS_ACCESS_KEY_ID  --storageProperty s3.secret.env.var:AWS_SECRET_ACCESS_KEY --storageProperty endpoint:https://s3.${AWS_REGION}.amazonaws.com"
AZ_PARAMS="--storageProperty az.accountName.env.var:AZURE_STORAGE_ACCOUNT_NAME  --storageProperty az.accountKey.env.var:AZURE_ACCOUNT_KEY --storageProperty endpoint:https://${AZURE_STORAGE_ACCOUNT_NAME}.blob.core.windows.net"
GCP_CREDENTIAL_PATH="/var/run/secrets/cloud-credentials-cache/gcp-credentials.json"
GCP_PARAMS="--storageProperty gs.credentials.path:${GCP_CREDENTIAL_PATH}"
BACKUP_LOCATION="${BACKUP_DIRECTORY}/${HOSTNAME}"

case "$BACKUP_DIRECTORY" in 
    s3://* )
        echo "S3 Bucket detected. Setting up backups in AWS S3"
        EXTRA_PARAMS="${AWS_PARAMS}"
        ;;
    az://* )
        echo "Azure Bucket detected. Setting up backups in Azure block storage"
        EXTRA_PARAMS="${AZ_PARAMS}"
        ;;
    gs://* )
        echo "Google Cloud Storage Bucket detected. Setting up backups in Google Cloud Storage"
        printf %s "$GOOGLE_CREDENTIALS_JSON" > ${GCP_CREDENTIAL_PATH}
        EXTRA_PARAMS="${GCP_PARAMS}"
        ;;
    *)
        EXTRA_PARAMS=""
        ;;
esac    

# Add optional backends to dsbackup command
if [ -n "${BACKENDS}" ]; then
    # busybox ash has no arrays: split BACKENDS by comma into a
    # space-separated list and word-split it in the for loop.
    backends=$(echo "$BACKENDS" | awk '{split($0,arr,",")} {for (i in arr) {print arr[i]}}')
    # Loop through backends and carry out dsbackup task
    for backend in ${backends}
    do
        EXTRA_PARAMS="${EXTRA_PARAMS} --backendName ${backend}"
    done
fi

echo "Storing backups in ${BACKUP_LOCATION}"

dsbackup create \
    --hostname localhost \
    --port 4444 \
    --bindDN uid=admin \
    --bindPassword "${ADMIN_PASSWORD}" \
    --backupLocation "${BACKUP_LOCATION}" \
    --recurringTask "${INCREMENTAL_CRON}" \
    --taskId "${TASK_NAME}" \
    --trustAll \
    $EXTRA_PARAMS
