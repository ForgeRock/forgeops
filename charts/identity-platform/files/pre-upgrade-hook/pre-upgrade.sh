#!/bin/sh

echo "Running pre-upgrade steps"

echo "Removing RoleBindings for Jobs"

RoleBindings="ds-snapshot keystore-create ssh-keygen"
for rb in $RoleBindings ; do
  echo "Removing $rb RoleBinding"
  kubectl delete rolebinding --ignore-not-found=true --namespace=$NAMESPACE $rb
done

echo "Finished pre-upgrade steps"
