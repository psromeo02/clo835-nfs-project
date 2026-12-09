#!/usr/bin/env bash
# CLO835 Semester Project 9 - NFS shared storage
# Stands up the whole system from a clean host (Docker, kind, kubectl only).
#
#   ./bootstrap.sh              create a kind cluster from kind-config.yaml, then deploy
#   ./bootstrap.sh --existing   deploy onto the cluster of the current kubectl context
#                               (used for the kubeadm cluster on AWS, see runbook.md)
set -euo pipefail

# ---- The ONE place the student ID is set. It flows into the namespace, every
# ---- resource name, the PV name, the log file name and every line written.
STUDENT_ID="148442247"

NS="nfs-${STUDENT_ID}"
MODE="${1:-kind}"
START=$(date +%s)
cd "$(dirname "$0")"

say()  { printf '\n==> %s\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || { echo "ERROR: '$1' is not installed"; exit 1; }; }

# Fill in the placeholders of a manifest and print it (nothing rendered is saved to disk)
render() { sed -e "s/__SID__/${STUDENT_ID}/g" -e "s/__NFS_IP__/${NFS_IP:-}/g" "$1"; }
apply()  { render "$1" | kubectl apply -f -; }

need kubectl
if [ "$MODE" = "kind" ] || [ "$MODE" = "--kind" ]; then
  need docker
  need kind
  if kind get clusters 2>/dev/null | grep -qx kind; then
    say "kind cluster 'kind' already exists - reusing it"
  else
    say "Creating the kind cluster (1 control-plane + 2 workers)"
    kind create cluster --config kind-config.yaml --wait 180s
  fi
  kubectl config use-context kind-kind
elif [ "$MODE" = "--existing" ]; then
  say "Using the current kubectl context: $(kubectl config current-context)"
else
  echo "Usage: $0 [--existing]"; exit 1
fi

say "Waiting for all nodes to be Ready"
kubectl wait --for=condition=Ready nodes --all --timeout=300s
kubectl get nodes -o wide

if ! kubectl get storageclass standard >/dev/null 2>&1; then
  echo "ERROR: StorageClass 'standard' (local-path) not found. kind has it by default;"
  echo "       on kubeadm, apply local-path-storage.yaml first (see runbook.md)."
  exit 1
fi

say "1/5 Namespace, backing RWO PVC, NFS server and its Service"
apply manifests/00-namespace.yaml
apply manifests/01-backing-pvc.yaml
apply manifests/02-nfs-server.yaml
apply manifests/03-nfs-service.yaml
kubectl -n "$NS" rollout status "deployment/nfs-server-${STUDENT_ID}" --timeout=300s

say "2/5 Rendering the PV template with the live Service ClusterIP"
NFS_IP=$(kubectl -n "$NS" get svc "nfs-svc-${STUDENT_ID}" -o jsonpath='{.spec.clusterIP}')
echo "NFS Service ClusterIP = ${NFS_IP}"
apply manifests/04-pv-nfs.yaml.tpl

say "3/5 Shared RWX PVC (binds to the PV by name)"
apply manifests/05-pvc-shared.yaml
for _ in $(seq 1 30); do
  [ "$(kubectl -n "$NS" get pvc "pvc-shared-${STUDENT_ID}" -o jsonpath='{.status.phase}')" = "Bound" ] && break
  sleep 2
done
kubectl -n "$NS" get pvc "pvc-shared-${STUDENT_ID}"

say "4/5 Secret, writer and the two readers"
# The writer reads STUDENT_ID from a Kubernetes Secret. It is created here from the
# one variable at the top, so no value is committed to git.
kubectl -n "$NS" create secret generic "writer-secret-${STUDENT_ID}" \
  --from-literal=STUDENT_ID="${STUDENT_ID}" --dry-run=client -o yaml | kubectl apply -f -
apply manifests/06-writer.yaml
apply manifests/07-readers.yaml
kubectl -n "$NS" rollout status "deployment/writer-${STUDENT_ID}" --timeout=300s
kubectl -n "$NS" rollout status "deployment/reader-${STUDENT_ID}" --timeout=300s

say "5/5 Waiting for the writer to produce at least 5 lines"
LINES=0
for _ in $(seq 1 60); do
  LINES=$(kubectl -n "$NS" exec "deploy/writer-${STUDENT_ID}" -- \
            sh -c "wc -l < /data/log-${STUDENT_ID}.txt 2>/dev/null || echo 0" | tr -d ' ')
  [ "${LINES:-0}" -ge 5 ] && break
  sleep 2
done
echo "Lines in /data/log-${STUDENT_ID}.txt: ${LINES}"
kubectl -n "$NS" exec "deploy/writer-${STUDENT_ID}" -- tail -5 "/data/log-${STUDENT_ID}.txt"

say "Final state"
kubectl get pv,pvc,pods -n "$NS" -o wide
echo
echo "Bootstrap finished in $(( $(date +%s) - START )) seconds."
