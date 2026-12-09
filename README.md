# CLO835 Semester Project 9 – NFS shared storage

**Sharun Manakkara · Student ID 148442247 · CLO835 Fall 2026**

An in-cluster NFS server exports one shared filesystem. One writer and two readers mount it
**ReadWriteMany** from different nodes. Because the data lives on shared storage and not in a pod,
killing the writer (or the NFS server) loses no written data: the replacement pod mounts the same
share and continues the same file.

```
control-plane node                       worker 1 / worker 2
┌──────────────────────────────┐         ┌──────────────────────────────┐
│ nfs-server-148442247 (pod)   │  NFS    │ writer-148442247   (pod)     │
│   /nfsshare ← nfs-backend    │◄────────┤ reader-148442247   (pod x2,  │
│   PVC (RWO, local-path)      │ 2049/TCP│   one per worker)            │
└──────────────▲───────────────┘         └──────────────┬───────────────┘
               │ ClusterIP Service nfs-svc-148442247     │ all mount pvc-shared-148442247
               └──────── PV pv-nfs-148442247 (RWX, nfs.server = ClusterIP, Retain) ◄┘
```

## Quick start

```bash
./bootstrap.sh            # kind cluster from kind-config.yaml + everything else
./bootstrap.sh --existing # deploy onto the current kubectl context (kubeadm on AWS)
```

Needs only Docker, kind and kubectl. The student ID is set **once**, at the top of `bootstrap.sh`,
and is substituted into every manifest (`__SID__`) at apply time. The PV is a template
(`__NFS_IP__`) filled with the live Service ClusterIP; no rendered file is committed.

## Repository layout

| Path | What it is |
|---|---|
| `kind-config.yaml` | kind cluster: 1 control-plane + 2 workers |
| `manifests/00-namespace.yaml` | namespace `nfs-<ID>` |
| `manifests/01-backing-pvc.yaml` | NFS server disk – 1Gi RWO, StorageClass `standard` |
| `manifests/02-nfs-server.yaml` | NFS server Deployment (privileged, exports `/nfsshare`) |
| `manifests/03-nfs-service.yaml` | ClusterIP Service on 2049/TCP |
| `manifests/04-pv-nfs.yaml.tpl` | static RWX NFS PV template (ClusterIP filled at bootstrap) |
| `manifests/05-pvc-shared.yaml` | RWX claim bound to the PV by `volumeName` |
| `manifests/06-writer.yaml` | writer Deployment – appends a line every 2 s; reads `STUDENT_ID` from a Secret |
| `manifests/07-readers.yaml` | 2 readers, anti-affinity → different workers, read-only |
| `manifests/rwo-conflict.yaml` | demo pod that stays Pending (RWO vs RWX) |
| `bootstrap.sh` | stands everything up from nothing |
| `runbook.md` | every demo and recovery procedure, with exact commands |
| `evidence/` | terminal transcripts of my own dry runs |

The writer reads `STUDENT_ID` from a Kubernetes **Secret** (`writer-secret-<ID>`) that bootstrap.sh creates at run time, so no value is committed. No passwords or tokens are committed. Teardown: `kind delete cluster`.
