#!/usr/bin/env bash
# Runs the Deny admission policies on our manifests and on the charts CI rendered into $1, offline.
set -euo pipefail

rendered=$1
work=$(mktemp -d)
workloads='Pod|Deployment|StatefulSet|DaemonSet|ReplicaSet|Job|CronJob'
others='Service|Ingress|NetworkPolicy|Namespace'

mapfile -t files < <(find kubernetes -name '*.yaml' ! -name values.yaml ! -name kustomization.yaml \
  ! -path 'kubernetes/kyverno-policies/*' ! -path 'kubernetes/admission-policies/*')
for f in "${files[@]}" "$rendered"/*.yaml; do printf -- '---\n'; cat "$f"; printf '\n'; done > "$work/all.yaml"

pick() {
  yq ea "select(.kind | test(\"^($1)\$\")) | select(.metadata.annotations[\"helm.sh/hook\"] != \"test\")" \
    "$work/all.yaml"
}
pick "$workloads" > "$work/workloads.yaml"
pick "$others" > "$work/others.yaml"

# Mock Namespaces for namespaceObject and namespaceSelector: those in Git with their labels,
# plus any other namespace a resource names.
yq ea '
  [select(.kind == "Namespace") | {"name": .metadata.name, "labels": (.metadata.labels // {})}] as $declared
  | [.metadata.namespace | select(. != null)] as $used
  | ($declared + [$used[] | {"name": ., "labels": {}}]) | unique_by(.name)
  | map(.labels["kubernetes.io/metadata.name"] = .name)
  | {"apiVersion": "cli.kyverno.io/v1alpha1", "kind": "Value", "metadata": {"name": "values"},
     "namespaceSelector": .,
     "namespaces": map({"apiVersion": "v1", "kind": "Namespace", "metadata": .})}
' "$work/all.yaml" > "$work/values.yaml"

# Deny policies that judge an object by its content; namespace-role-label-guard judges who sends it.
mapfile -t policies < <(grep -l 'validationActions: \[Deny\]' kubernetes/kyverno-policies/*.yaml \
  | grep -v namespace-role-label-guard)

kyverno apply "${policies[@]}" -f "$work/values.yaml" -r "$work/workloads.yaml" -r "$work/others.yaml"
# The CLI checks a plain ValidatingAdmissionPolicy against every kind it's given, not just its match rules.
kyverno apply kubernetes/admission-policies/disallow-latest-tag.yaml kubernetes/admission-policies/bindings.yaml \
  -f "$work/values.yaml" -r "$work/workloads.yaml"
