# Runbook – Project 9: NFS shared storage

Student: Sharun Manakkara · Student ID: **148442247** · Namespace: `nfs-148442247`

Every procedure below is copy-pasteable. Run this first in every new terminal:

```bash
SID=148442247
NS=nfs-$SID
```

| Object | Name | Where it runs |
|---|---|---|
| Namespace | `nfs-148442247` | – |
| Backing PVC (RWO, local-path `standard`) | `nfs-backend-148442247` | disk on the control-plane node |
| NFS server Deployment (1 replica) | `nfs-server-148442247` | control-plane node (nodeSelector + toleration) |
| Service (ClusterIP, 2049/TCP) | `nfs-svc-148442247` | – |
| PV (RWX, NFS, Retain, cluster-scoped) | `pv-nfs-148442247` | rendered from `manifests/04-pv-nfs.yaml.tpl` |
| Shared PVC (RWX) | `pvc-shared-148442247` | bound by `volumeName` |
| Secret | `writer-secret-148442247` | holds `STUDENT_ID`; created by bootstrap.sh, read by the writer |
| Writer Deployment (1 replica) | `writer-148442247` | any worker |
| Reader Deployment (2 replicas, anti-affinity) | `reader-148442247` | one per worker |
| Demo pod | `rwo-conflict-148442247` | stays Pending |

---

## 1. Bootstrap from a clean host

Requirements: Docker, kind and kubectl. Nothing else.

```bash
git clone https://github.com/psromeo02/clo835-nfs-project.git
cd clo835-nfs-project
./bootstrap.sh
```

- **Expected duration:** about 3–6 minutes. Most of it is pulling the kind node image and three container images on the first run. The target is under 15 minutes.
- **Expected final output:** `kubectl get pv,pvc,pods -n nfs-148442247 -o wide` showing:
  - `pv-nfs-148442247` and `pvc-shared-148442247` **Bound** (RWX), and `nfs-backend-148442247` **Bound** (RWO)
  - 1 `nfs-server`, 1 `writer` and 2 `reader` pods **Running**, with the two readers on different workers
  - the last 5 lines of `/data/log-148442247.txt`, and `Bootstrap finished in N seconds.`

To record evidence of a dry run:
```bash
script -q -c ./bootstrap.sh evidence/bootstrap-kind.txt
```

**NFS client utilities on the kind nodes.** The `kindest/node` image already contains `nfs-common` (which provides `mount.nfs`). This is how I verified it:
```bash
docker exec kind-worker  dpkg -l nfs-common | tail -1
docker exec kind-worker2 which mount.nfs
```

**Secret.** `bootstrap.sh` creates the Secret `writer-secret-148442247` from the `STUDENT_ID` variable at its top (`kubectl create secret generic ... --from-literal`), so no value is committed to git. The writer reads it with `secretKeyRef` and writes it into every line:
```bash
kubectl -n $NS get secret writer-secret-$SID
kubectl -n $NS exec deploy/writer-$SID -- printenv STUDENT_ID
```

**Privileged.** `itsthenetwork/nfs-server-alpine` runs the **kernel** NFS server (`nfsd`) and mounts `/proc/fs/nfsd`, so the container needs `privileged: true`. The kernel loads the `nfsd` module by itself when the container mounts `/proc/fs/nfsd` (tested on a clean host). If a host blocks that and the server pod crashes with a message about `nfsd`, run `sudo modprobe nfsd` once, then `kubectl -n $NS rollout restart deploy/nfs-server-$SID`.

### 1b. Deploy on the kubeadm cluster on AWS (presentation cluster)

The course's **Week10** Terraform builds 1 master and 2 workers, and puts `local-path-storage.yaml` on the master. That file creates the StorageClass `standard`, the same name kind uses.

On my own machine:
```bash
cd ~/CLO835_Fall_2026 && git fetch && git reset --hard origin/master
cd Week10 && terraform init && terraform apply        # key_name: vockey
terraform output public_ips
# wait about 4 minutes
for ip in <master-ip> <worker1-ip> <worker2-ip>; do
  ssh -o StrictHostKeyChecking=accept-new -i ~/labsuser.pem ubuntu@$ip \
    'sudo apt-get update -qq && sudo apt-get install -y -qq nfs-common && sudo modprobe nfsd && echo "$(hostname) ok"'
done
ssh -i ~/labsuser.pem ubuntu@<master-ip>
```

On the master:
```bash
kubectl apply -f local-path-storage.yaml
kubectl -n local-path-storage rollout status deployment/local-path-provisioner
kubectl get storageclass                       # standard (default)
git clone https://github.com/psromeo02/clo835-nfs-project.git
cd clo835-nfs-project
./bootstrap.sh --existing
```

kubeadm nodes do **not** have `nfs-common` by default, which is why the loop above installs it. Without it, the kubelet cannot mount the PV and the pods stay in `ContainerCreating`.

---

## 2. Verify the share is live

Prediction: both readers and the writer see the same file. It grows by one line every 2 seconds, and every line carries `148442247`.

```bash
for p in $(kubectl -n $NS get pods -l app=reader -o name); do
  echo "== $p"; kubectl -n $NS exec $p -- tail -3 /data/log-$SID.txt
done
echo "== writer"; kubectl -n $NS exec deploy/writer-$SID -- tail -3 /data/log-$SID.txt
kubectl -n $NS logs -l app=reader --tail=3 --prefix      # the tail -F stream of each reader
```

## 3. Show which node each pod is on

```bash
kubectl get pods -o wide -n $NS
kubectl get pv,pvc -n $NS
kubectl get pv pv-nfs-$SID -o yaml | grep -A3 "nfs:"     # server: <ClusterIP>, path: /
kubectl -n $NS get svc nfs-svc-$SID                       # same ClusterIP
```

## 4. RWO vs RWX

Prediction: the conflict pod stays **Pending**. It wants the RWO backing disk, but it must avoid the server's node, and the local-path volume is pinned to that node.

```bash
sed "s/__SID__/$SID/g" manifests/rwo-conflict.yaml | kubectl apply -f -
sleep 5
kubectl -n $NS get pod rwo-conflict-$SID -o wide
kubectl -n $NS describe pod rwo-conflict-$SID | sed -n '/Events:/,$p'
# expected event (tested on kind): FailedScheduling  0/3 nodes are available: 1 node(s) had untolerated taint(s),
#   2 node(s) didn't match PersistentVolume's node affinity
kubectl get pv $(kubectl -n $NS get pvc nfs-backend-$SID -o jsonpath='{.spec.volumeName}') -o yaml | grep -A6 nodeAffinity
kubectl -n $NS get pods -l app=reader -o wide            # contrast: 2 readers, 2 nodes, one RWX claim
kubectl -n $NS delete pod rwo-conflict-$SID --now
```

## 5. Kill the writer and prove continuity

Prediction: the Deployment creates a replacement pod with a new name within seconds. The file keeps every old line, and new lines continue with the new hostname, starting again at `seq=1`.

```bash
kubectl -n $NS get pods -l app=writer -o wide
kubectl -n $NS delete pod -l app=writer          # or: kubectl -n $NS delete pod <writer-pod>
kubectl -n $NS get pods -l app=writer -w         # Ctrl+C once the new pod is Running
```

Prove it with these commands:
```bash
kubectl -n $NS exec deploy/reader-$SID -- grep -B3 -A2 " seq=1$" /data/log-$SID.txt   # hand-over point
kubectl -n $NS exec deploy/reader-$SID -- tail -20 /data/log-$SID.txt                    # latest lines, new pod name
kubectl -n $NS exec deploy/reader-$SID -- sh -c "awk '{print \$2}' /data/log-$SID.txt | sort | uniq -c"   # lines per pod name
kubectl -n $NS exec deploy/reader-$SID -- grep -c "^$SID " /data/log-$SID.txt                         # total lines
```

**How to quantify the gap.** Every line has the pod name, a timestamp and a per-pod `seq`.
- The old pod's `seq` must be continuous up to its last line, with no missing numbers. That proves nothing it wrote was lost or truncated.
- Take the timestamp of the old pod's **last** line (T1) and the new pod's **first** line (T2). At one line per 2 s, the number of writes that never happened is `(T2 − T1)/2 − 1`.
- Example: if T1 = 10:00:10 and T2 = 10:00:18, then (8/2) − 1 = **3 missed writes**. Lines are only missing for the downtime. No written line is lost.
- If the instructor kills the process with `kubectl exec ... kill 1`, the container restarts **in the same pod**, so the pod name stays the same and only `seq` restarts at 1.
- If the instructor drains the writer's node:
  ```bash
  kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
  ```
  The writer moves to the other worker. The reader on that node goes **Pending**, because there's only one worker left and the anti-affinity is "required". `kubectl uncordon <node>` brings it back. The NFS server is never affected, because it runs on the control plane.

## 6. Scale writers to 2 – concurrent writes

Prediction: two hostnames appear interleaved in the same file, each with its own `seq`.

Rehearsal result on kind: `s5vzt` (kind-worker2) wrote on even seconds and `vjtxv` (kind-worker)
on odd seconds, alternating line by line, each with an unbroken `seq`.

```bash
kubectl -n $NS scale deployment writer-$SID --replicas=2
kubectl -n $NS get pods -l app=writer -o wide
kubectl -n $NS exec deploy/reader-$SID -- tail -20 /data/log-$SID.txt
kubectl -n $NS exec deploy/reader-$SID -- tail -f /data/log-$SID.txt    # live; Ctrl+C to stop
kubectl -n $NS logs -l app=reader --tail=10 -f --max-log-requests=2     # Ctrl+C to stop
kubectl -n $NS scale deployment writer-$SID --replicas=1                  # back to one writer
```

**Risks:**
- NFS gives a shared file, not coordination. There's no file locking here. With NFS `O_APPEND`, the client computes the end-of-file and then writes, which isn't atomic across clients, so two writers can **overwrite each other's line** (last write wins).
- Writes can be **interleaved or torn** if a line is bigger than one write.
- Client-side caching (close-to-open consistency) means one reader may briefly see a **stale size**.
- Order across writers is not guaranteed.

**Mitigations:**
- Give each writer its own file, for example `log-$SID-$HOSTNAME.txt`.
- Use `flock` around each append.
- Make the writer a single replica, or a leader-elected one.
- For real data, send writes through something designed for concurrency, such as a database or a queue (PostgreSQL, Kafka or Redis streams), instead of a shared file.

## 7. Kill the NFS server, watch I/O stall, then recover

Prediction: the readers' `tail -F` **freezes** and the writer blocks, because these are NFS *hard* mounts, which wait instead of failing. When the Deployment starts a new server pod on the same node with the same disk, behind the same ClusterIP, I/O resumes. That can take up to about 90 s because of the NFSv4 grace period. No data is lost.

```bash
kubectl -n $NS logs -l app=reader --tail=3 -f --max-log-requests=2 &      # live view
kubectl -n $NS delete pod -l app=nfs-server
kubectl -n $NS get pods -l app=nfs-server -w                              # Ctrl+C when Running 1/1
# wait for the readers' stream to move again, then:
kill %1
kubectl -n $NS exec deploy/reader-$SID -- tail -5 /data/log-$SID.txt
# gap finder: every place where two lines are more than 3 s apart
kubectl -n $NS exec deploy/reader-$SID -- awk '{split($3,t,":"); s=t[1]*3600+t[2]*60+t[3]; if (p && s-p>3) print "GAP " s-p "s before: " $0; p=s}' /data/log-$SID.txt
```

Rehearsal result on kind: `GAP 98s before: ... seq=239`. The line before was seq=238, so the writer was frozen for 98 s and no write was lost.

**Why the data survived:**
- The data lives on the **backing PVC**, not in the server pod. The new pod mounts the same local-path volume.
- The Service ClusterIP didn't change, so the PV still points at the right place.
- The shared PV is `Retain`, so even deleting its claim would never delete the data.

## 8. Re-render the PV if the Service ClusterIP changes (cluster rebuild)

The `nfs` field of a PV can't be edited, so delete and re-create it:
```bash
NFS_IP=$(kubectl -n $NS get svc nfs-svc-$SID -o jsonpath='{.spec.clusterIP}')
echo $NFS_IP
kubectl -n $NS delete deploy writer-$SID reader-$SID
kubectl -n $NS delete pvc pvc-shared-$SID
kubectl delete pv pv-nfs-$SID
sed -e "s/__SID__/$SID/g" -e "s/__NFS_IP__/$NFS_IP/g" manifests/04-pv-nfs.yaml.tpl | kubectl apply -f -
for f in manifests/05-pvc-shared.yaml manifests/06-writer.yaml manifests/07-readers.yaml; do
  sed "s/__SID__/$SID/g" $f | kubectl apply -f -
done
kubectl get pv pv-nfs-$SID -o jsonpath='{.spec.nfs.server}{"\n"}'
```
Re-running `./bootstrap.sh` on a new cluster does all of this automatically.

## 9. Tear down

Delete the namespace first, while the NFS server is still running. If the
cluster is deleted first, the NFS server dies before its clients, so the
pods' hard NFS mounts hang and Docker can't kill the worker containers.

```bash
kubectl delete ns nfs-$SID --wait      # clients unmount while server is alive
kind delete cluster                    # kind host
# AWS: from the Week10 folder on my own machine
terraform destroy
```

## 10. Live break and repair: NFS server stopped

**What I break:** I scale the NFS server Deployment to 0 replicas. Unlike deleting
the pod (section 7), the Deployment now *wants* 0 pods, so Kubernetes will not heal
it by itself. I have to diagnose and repair it.

**Prediction:**
- The Service `nfs-svc` stays, with the same ClusterIP, but it has **no endpoints**.
- The writer and readers stay `Running` with 0 restarts, but they **freeze**: NFS hard
  mounts wait for the server instead of returning an error.
- The log file stops growing. Nothing is lost.

**Rule while it's broken:** don't run commands that read `/data` (`exec ... tail`),
because they would hang too. Diagnose from the Kubernetes API and from container logs.

### Break
```bash
kubectl -n $NS scale deploy/nfs-server-$SID --replicas=0
```

### Verify the failure (symptom → cause)
```bash
kubectl -n $NS get pods -o wide                     # no nfs-server pod; clients still Running
kubectl -n $NS logs deploy/reader-$SID --tail=1     # run twice, 10 s apart: same last line, so the stream stopped
kubectl -n $NS get deploy                           # nfs-server READY 0/0  <- the cause
kubectl -n $NS get endpointslices -l kubernetes.io/service-name=nfs-svc-$SID   # ENDPOINTS <unset>: the Service points at nothing
```
Diagnosis path: clients frozen → the PV points at the ClusterIP → does the Service
have endpoints? No → is there a server pod? No → the Deployment has 0 replicas.

### Repair
```bash
kubectl -n $NS scale deploy/nfs-server-$SID --replicas=1
kubectl -n $NS rollout status deploy/nfs-server-$SID
# if this waits more than ~30 s: kubectl -n $NS describe pod -l app=nfs-server | tail -10
#   ImagePullBackOff -> the manifest needs imagePullPolicy: IfNotPresent (already set in 02-nfs-server.yaml)
kubectl -n $NS get endpointslices -l kubernetes.io/service-name=nfs-svc-$SID   # pod IP:2049 is back
```
The new server starts on the control plane (nodeSelector) with the same RWO disk.
It begins with the NFSv4 grace period, so clients resume after up to ~90 s.

### Verify the repair
```bash
kubectl -n $NS logs deploy/reader-$SID --tail=2     # new lines flowing again
kubectl -n $NS exec deploy/reader-$SID -- awk '{split($3,t,":"); s=t[1]*3600+t[2]*60+t[3]; if (p && s-p>3) print "GAP " s-p "s before: " $0; p=s}' /data/log-$SID.txt
kubectl -n $NS get pods -o wide                     # all Running, clients still 0 restarts
```
Success: a new GAP line for the outage, the seq number right after the gap is
the previous seq + 1 (no holes), and the writer and readers never restarted.

### Backup scenario (quick, if time is short): writer's Secret deleted
```bash
kubectl -n $NS delete secret writer-secret-$SID
kubectl -n $NS delete pod -l app=writer             # new pod can't start
kubectl -n $NS get pods -l app=writer               # CreateContainerConfigError
kubectl -n $NS describe pod -l app=writer | tail -5 # secret "writer-secret-..." not found
kubectl -n $NS create secret generic writer-secret-$SID --from-literal=STUDENT_ID=$SID
kubectl -n $NS get pods -l app=writer -w            # kubelet retries, pod becomes Running
```

