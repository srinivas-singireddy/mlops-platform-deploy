#!/usr/bin/env bash
# Render every ArgoCD Application in apps/ the way ArgoCD would, then validate
# the output (and the plain manifests next to it) with kubeconform.
# Used by the PR check; runnable locally. bash 3.2 compatible (macOS).
# Handles: .spec.sources with $values/ valueFiles, .spec.source with inline
# helm.values, OCI chart repos (repoURL without scheme), plain manifests.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

K8S_VERSION="${K8S_VERSION:-1.35.0}"
OUT="${OUT:-$(mktemp -d)}"
mkdir -p "$OUT/rendered" "$OUT/values"
fail=0

for app in apps/*/application.yaml; do
  name=$(yq '.metadata.name' "$app")
  ns=$(yq '.spec.destination.namespace' "$app")
  src=$(yq -o=json '(.spec.source // (.spec.sources[] | select(has("chart"))))' "$app")
  chart=$(printf '%s' "$src" | yq -p=json '.chart // ""')
  if [ -z "$chart" ]; then
    echo "== $name: no Helm chart (plain manifests only)"
    continue
  fi
  repo=$(printf '%s' "$src" | yq -p=json '.repoURL')
  ver=$(printf '%s' "$src" | yq -p=json '.targetRevision')
  rel=$(printf '%s' "$src" | yq -p=json '.helm.releaseName // ""')
  [ -z "$rel" ] && rel="$name"

  args=()
  for vf in $(printf '%s' "$src" | yq -p=json '.helm.valueFiles // [] | .[]'); do
    args+=(-f "${vf#\$values/}")
  done
  inline=$(printf '%s' "$src" | yq -p=json '.helm.values // ""')
  if [ -n "$inline" ]; then
    printf '%s\n' "$inline" > "$OUT/values/$name.yaml"
    args+=(-f "$OUT/values/$name.yaml")
  fi

  case "$repo" in
    *://*) ref=(--repo "$repo" "$chart") ;;
    *)     ref=("oci://$repo/$chart") ;;
  esac

  echo "== $name: $chart $ver from $repo -> namespace $ns"
  if ! helm template "$rel" "${ref[@]}" --version "$ver" --namespace "$ns" \
       ${args[@]+"${args[@]}"} > "$OUT/rendered/$name.yaml"; then
    echo "ERROR: helm template failed for $name"
    fail=1
  fi
done

echo "== kubeconform (Kubernetes $K8S_VERSION)"
manifests=$(ls apps/*/*.yaml | grep -v '/values.yaml$')
kubeconform -strict -summary -kubernetes-version "$K8S_VERSION" \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  -ignore-missing-schemas \
  $manifests "$OUT"/rendered/*.yaml || fail=1

echo "rendered output: $OUT/rendered"
exit $fail