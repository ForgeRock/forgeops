#!/usr/bin/env bash
# Deploys prometheus-operator Helm Chart and Ping Identity Platform Metrics which include custom
# endpoints, alerting rules and Grafana dashboards.
# ./prometheus-deploy.sh -n namespace - deploy to different namespace than monitoring.
# ./prometheus-deploy.sh -v values file - use different custom values file.
# ./prometheus-deploy.sh -d - delete deployment.
#
# Prerequisite: Helm version 3.13 or higher.

# You can deploy your own custom values file by using the -v <values file> flag.
set -oe pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"
ADDONS_BASE="${ADDONS_BASE:-${DIR}/../etc/addons}"
ADDONS_DIR="${ADDONS_BASE}/prometheus"
PROM_VALUES="${ADDONS_DIR}/prometheus-operator.yaml"
NAMESPACE=monitoring

PROMETHEUS_CRDS=(
    prometheuses.monitoring.coreos.com
    prometheusrules.monitoring.coreos.com
    servicemonitors.monitoring.coreos.com
    podmonitors.monitoring.coreos.com
    alertmanagers.monitoring.coreos.com
    alertmanagerconfigs.monitoring.coreos.com
    probes.monitoring.coreos.com
    prometheusagents.monitoring.coreos.com
    scrapeconfigs.monitoring.coreos.com
    thanosrulers.monitoring.coreos.com
)

PROMETHEUS_WORKLOAD_CRDS=(
    prometheuses.monitoring.coreos.com
    alertmanagers.monitoring.coreos.com
    prometheusagents.monitoring.coreos.com
    thanosrulers.monitoring.coreos.com
)

cleanup_failures=0

record_cleanup_failure() {
    printf '*** Cleanup failed: %s ***\n' "$*" >&2
    cleanup_failures=$((cleanup_failures + 1))
}

run_cleanup() {
    if "$@"; then
        return 0
    else
        local status=$?
        record_cleanup_failure "command exited with status $status: $*"
        return 0
    fi
}

USAGE="Usage: $0 [-n <namespace>] [-v <values file>] [-d]"

# Create namespace
create_ns() {
    ns=$(kubectl get namespace | grep $NAMESPACE | awk '{ print $1 }' || true)

    if [ -z "${ns}" ]; then
        kubectl create namespace $NAMESPACE
    else
        printf "*** $NAMESPACE namespace already exists ***\n"
    fi
}

# deploy Prometheus Operator and forgerock metrics
deploy() {

    # Deploy self-signed cert-manager issuer to generate a certificate for the webhook connection
    kubectl apply -f - <<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
    name: selfsigned-issuer
    namespace: $NAMESPACE
spec:
    selfSigned: {}
EOF

    # Add prometheus-community repo to helm
    helm repo add "prometheus-community" "https://prometheus-community.github.io/helm-charts" --force-update
    helm repo update
    helm upgrade -i prometheus-operator prometheus-community/kube-prometheus-stack  -f $PROM_VALUES --namespace=$NAMESPACE

    established_crds=()
    for crd in "${PROMETHEUS_CRDS[@]}"; do
        established_crds+=("crd/${crd}")
    done
    kubectl -n $NAMESPACE wait --for condition=established --timeout=60s \
        "${established_crds[@]}"

    kubectl -n $NAMESPACE wait --for condition=Ready --timeout=60s pod --all
    # Install/Upgrade forgerock-servicemonitors
    helm upgrade -i forgerock-metrics ${ADDONS_DIR}/forgerock-metrics --namespace=$NAMESPACE
}

# Delete all
delete() {

    # Delete forgerock-metrics Helm chart
    run_cleanup helm uninstall forgerock-metrics --namespace="$NAMESPACE" \
        --ignore-not-found --wait --timeout=5m

    # Delete workload custom resources independently while the operator is still
    # running. Missing CRDs are safe, but kubectl/API failures are reported.
    for crd in "${PROMETHEUS_WORKLOAD_CRDS[@]}"; do
        if installed_crd=$(kubectl get crd "$crd" --ignore-not-found -o name); then
            if [[ -n "$installed_crd" ]]; then
                run_cleanup kubectl delete --wait=true --timeout=5m \
                    --ignore-not-found --namespace="$NAMESPACE" "$crd" --all
            fi
        else
            record_cleanup_failure "unable to check for CRD $crd"
        fi
    done

    # Custom resource deletion can complete before the workload pods terminate.
    run_cleanup kubectl wait --for=delete --timeout=5m --namespace="$NAMESPACE" \
        --selector=app.kubernetes.io/managed-by=prometheus-operator pod

    # Delete Prometheus Operator Helm chart
    run_cleanup helm uninstall prometheus-operator --namespace="$NAMESPACE" \
        --ignore-not-found --wait --timeout=5m

    # Delete CRDs after all custom resources have been removed.
    run_cleanup kubectl delete --wait=true --timeout=5m --ignore-not-found crd \
        "${PROMETHEUS_CRDS[@]}"

    # Delete monitoring namespace
    run_cleanup kubectl delete --wait=true --timeout=5m --ignore-not-found \
        ns "$NAMESPACE"

    if ((cleanup_failures > 0)); then
        printf '*** Prometheus cleanup completed with %d failure(s) ***\n' \
            "$cleanup_failures" >&2
        return 1
    fi
}

# Output help if -h is included
if [[ $1 == "-h" ]];then
    echo $USAGE
    echo "-n <namespace>    namespace"
    echo "-v <values file>  add custom values file for Prometheus operator (relative to $ADDONS_DIR)"
    echo "-d delete Prometheus Operator and Forgerock metrics"
    echo "  Warning: also deletes Prometheus CRDs cluster-wide, which can affect other installations"
    exit
fi

# Read arguments
while getopts :n:v:d option; do
    case "${option}" in
        n) NAMESPACE=${OPTARG};;
        v) VALUES=${OPTARG};;
        \?) echo "Error: Incorrect usage"
            echo $USAGE
            exit 1;;
    esac
done

echo -e "\n**This script requires Helm version 3.13 or later.**\n"

## Validate arguments
# set custom yaml file if not provided with the -v arg
[ $VALUES ] && PROM_VALUES="${ADDONS_DIR}/${VALUES}"
# delete chart if -d select
if [[ ${1} =~ "-d" ]]; then
    delete
    exit $?
fi

# Create namespace
create_ns

# Deploy to cluster
deploy
