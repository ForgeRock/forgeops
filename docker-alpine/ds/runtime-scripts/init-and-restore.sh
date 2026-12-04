#!/bin/sh
# Simple script to automatically restore DS from backups
# Note: This script assumes it runs in a k8s init-container with the proper volumes and environment variables attached.
# Shared by the Debian and Alpine image lines: POSIX sh only —
#   - busybox ls has no GNU "-I pattern" flag: filter lost+found with grep
#   - no arrays: DSBACKUP_HOSTS handled via word-splitting and a "case" membership test
#   - the disaster-recovery backend list is walked with while-read instead of
#     a bash array with arithmetic indexing
#   - no "exit -1" (busybox rejects negative exit codes); no GNU-only flags

# Required environment variables:
# AUTORESTORE_FROM_DSBACKUP: Set to true to restore from backup. Defaults to false
# GOOGLE_CREDENTIALS_JSON: Contents of the service account JSON, if using Google Cloud. The SA must have write privileges in the desired bucket
# AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY: Access key and secret for AWS, if using S3.
# AZURE_STORAGE_ACCOUNT_NAME, AZURE_ACCOUNT_KEY: Storage account name and key, if using Azure

# Copying Google Cloud service account in to the credentials cache
GCP_CREDENTIAL_PATH="/var/run/secrets/cloud-credentials-cache/gcp-credentials.json"
printf %s "$GOOGLE_CREDENTIALS_JSON" > ${GCP_CREDENTIAL_PATH}

set -e

if [ -n "$(ls -A /opt/opendj/data | grep -v '^lost+found$')" ]; then
  echo "Found data present in /opt/opendj/data before PingDS initialization"
  DATA_PRESENT_BEFORE_INIT="true"
  ls -A /opt/opendj/data | grep -v '^lost+found$'
fi

# Initialize PingDS regardless of dsbackup restore settings
/opt/opendj/docker-entrypoint.sh initialize-only;

echo ""
if [ -z "${AUTORESTORE_FROM_DSBACKUP}" ] || [ "${AUTORESTORE_FROM_DSBACKUP}" != "true" ]; then
    echo "AUTORESTORE_FROM_DSBACKUP is missing or not set to true. Skipping restore"
    exit 0
else
    echo "AUTORESTORE_FROM_DSBACKUP is set to true. Will attempt to recover from backup"
fi

if [ -z "${DSBACKUP_DIRECTORY}" ]; then
    echo "If AUTORESTORE_FROM_DSBACKUP is enabled, DSBACKUP_DIRECTORY must be specified. "
    echo "DSBACKUP_DIRECTORY can be set to: /mount/path | /local/path | s3://bucket/path | az://container/path | gs://bucket/path "
    echo "(recommended: mount a cloud bucket into the pod with a CSI driver and use its mount path;"
    echo " s3://, az:// and gs:// rely on the dsbackup cloud storage plugins, deprecated for removal in PingDS 9.0)"
    exit 1
else
    echo "DSBACKUP_DIRECTORY is set to $DSBACKUP_DIRECTORY"
fi

# Warn when the deprecated dsbackup cloud storage plugins are used
case "${DSBACKUP_DIRECTORY}" in
    s3://*|az://*|gs://* )
        echo "WARNING: s3://, az:// and gs:// backup locations use the dsbackup third-party"
        echo "cloud storage plugins, deprecated in PingDS 8.1 and scheduled for removal in"
        echo "PingDS 9.0. Preferred: mount the cloud storage into the pod with the cloud CSI"
        echo "driver and set DSBACKUP_DIRECTORY to the mount path. See the ForgeOps DS cloud"
        echo "backup documentation."
        ;;
esac

if [ -z "${DSBACKUP_HOSTS}" ]; then
    echo "If AUTORESTORE_FROM_DSBACKUP is enabled, DSBACKUP_HOSTS must be specified. "
    echo "DSBACKUP_HOSTS should contain the pod names. Example: 'ds-cts-0,ds-idrepo-0'"
    exit 1
else
    echo "DSBACKUP_HOSTS is set to $DSBACKUP_HOSTS"
fi

if [ -n "${DATA_PRESENT_BEFORE_INIT}" ] && [ "${DATA_PRESENT_BEFORE_INIT}" != "false" ]; then
   echo "****"
   echo "There's data already present in /opt/opendj/data. Skipping restore operation."
   echo "****"
   exit 0
fi

AWS_PARAMS="--storageProperty s3.keyId.env.var:AWS_ACCESS_KEY_ID  --storageProperty s3.secret.env.var:AWS_SECRET_ACCESS_KEY"
AZ_PARAMS="--storageProperty az.accountName.env.var:AZURE_STORAGE_ACCOUNT_NAME  --storageProperty az.accountKey.env.var:AZURE_ACCOUNT_KEY --storageProperty endpoint:https://${AZURE_STORAGE_ACCOUNT_NAME}.blob.core.windows.net"
GCP_PARAMS="--storageProperty gs.credentials.path:${GCP_CREDENTIAL_PATH}"
EXTRA_PARAMS=""

# Split the comma separated value in $DSBACKUP_HOSTS into a SPACE separated
# single-line list (busybox ash has no arrays; word splitting in "for" does
# the rest, and the space-joined form is also what the membership test below
# requires: a NEWLINE-joined list would never match " ${HOSTNAME} " because
# the separators are newlines, not spaces — the bash original's array
# expansion was space-joined, and tr preserves that).
HOSTS=$(echo "${DSBACKUP_HOSTS}" | tr ',' ' ')


case "$DSBACKUP_DIRECTORY" in
s3://* )
    echo "S3 Bucket detected. Restoring backups from AWS S3"
    EXTRA_PARAMS="${AWS_PARAMS}"
    ;;
az://* )
    echo "Azure Bucket detected. Restoring backups from Azure block storage"
    EXTRA_PARAMS="${AZ_PARAMS}"
    ;;
gs://* )
    echo "Google Cloud Storage Bucket detected. Restoring backups from GCS"
    EXTRA_PARAMS="${GCP_PARAMS}"
    ;;
*)
    echo "Restoring backups from local storage"
    EXTRA_PARAMS=""
    ;;
esac
# Recover from the first available backup that passes verification checks.
for host in ${HOSTS}; do
    # Remove the pod idx and compare. ex. ds-idrepo-2 => ds-idrepo-
    # if ds-idrepo- = ds-idrepo-, then attemp to restore from that $host backup
    if [ "$(printf %s "${HOSTNAME}" | sed 's/[0-9]\+$//')" = "$(printf %s "${host}" | sed 's/[0-9]\+$//')" ]; then
        BACKUP_NAME="${host}"
        BACKUP_LOCATION="${DSBACKUP_DIRECTORY}/${BACKUP_NAME}"

        echo "Attempting to verify backup from: ${BACKUP_LOCATION}"
        # If this host owns a backup task, restore the `tasks` backend. Else, skip the `tasks` backend.
        # POSIX replacement for the bash membership test: [[ " $HOSTS " =~ " $HOSTNAME " ]].
        # (HOSTS is space-joined by the tr above, so the delimiters match.)
        case " ${HOSTS} " in
            *" ${HOSTNAME} "*)
                BACKEND_NAMES=$(dsbackup list --last --verify --noPropertiesFile --backupLocation ${BACKUP_LOCATION} ${EXTRA_PARAMS} |
                    grep -i "backend name" | awk '{printf "%s %s ","--backendName", $3}')
                ;;
            *)
                BACKEND_NAMES=$(dsbackup list --last --verify --noPropertiesFile --backupLocation ${BACKUP_LOCATION} ${EXTRA_PARAMS} |
                    grep -i "backend name" | grep -v "tasks" | awk '{printf "%s %s ","--backendName", $3}')
                ;;
        esac
        if [ ! -z "${BACKEND_NAMES}" ]; then
            # Verification complete, we will use $BACKUP_LOCATION for restore
            break
        fi
    fi
done

if [ -z "${BACKUP_NAME:-}" ]; then
    echo "No suitable backup target was found for $HOSTNAME. Skipping restore"
    exit 0
else
    echo "BACKUP_NAME is set to $BACKUP_NAME"
fi

if [ ! -z "${BACKEND_NAMES}" ]; then
    echo "Verification completed."
    echo
    echo "Restoring backups from: ${BACKUP_LOCATION}"
    echo "Restoring ${BACKEND_NAMES}"
    dsbackup restore --offline --noPropertiesFile --backupLocation ${BACKUP_LOCATION} ${EXTRA_PARAMS} ${BACKEND_NAMES}
    echo "Restore operation completed."

    run_dr=$(dsrepl --help | awk '/disaster-recovery/ {split($1, cmd, "-"); if (cmd[1] == "disaster") print "true"}')
    if [ -n "${run_dr}" ]; then
        echo
        echo "Running disaster recovery with version: ${DISASTER_RECOVERY_ID}"
        # BACKEND_NAMES is a "--backendName <name> --backendName <name> ..." list.
        # Walk it pairwise (name=the --backendName marker, next token = the
        # backend name itself; busybox ash has no arrays). A `for` over
        # word-split output, NOT a piped while-read: the pipe would run the
        # loop in a subshell AND leave dsconfig/dsrepl reading the list on
        # stdin — any stdin read inside the loop would consume entries.
        # Backend names contain no whitespace, so word splitting is safe.
        for backend in $(printf '%s\n' ${BACKEND_NAMES} | awk 'NR % 2 == 0'); do
            [ -z "$backend" ] && continue
            # Clear per iteration: a `schema` backend (which skips the
            # dsconfig lookup) must not inherit the PREVIOUS backend's base
            # DNs and re-run disaster recovery on them.
            basedns=""
            if ! [ "${backend}" = "schema" ]; then
                basedns=$(dsconfig get-backend-prop --offline --script-friendly --no-prompt --backend-name ${backend} --property base-dn | awk '{print $2}')
            fi
            for basedn in ${basedns:-}; do
                echo "Running disaster recovery on basedn ${basedn} for backend ${backend}"
                dsrepl disaster-recovery --no-prompt --user-generated-id ${DISASTER_RECOVERY_ID} --baseDn "${basedn}"
            done
        done
        echo "Disaster recovery completed."
    else
        echo
        echo "Skipping disaster recovery because the server does not support local disaster recovery"
    fi
else
    echo "No Backup found in ${BACKUP_LOCATION}. There's nothing to restore"
fi
echo
