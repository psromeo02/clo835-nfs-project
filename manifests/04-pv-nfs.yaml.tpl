# Task 5 - static RWX PersistentVolume (cluster-scoped, so no namespace).
# TEMPLATE: bootstrap.sh replaces __NFS_IP__ with the Service ClusterIP.
# The kubelet on the node does the mount, and the node cannot resolve
# cluster DNS names (*.svc.cluster.local), so this must be an IP.
apiVersion: v1
kind: PersistentVolume
metadata:
  name: pv-nfs-__SID__
spec:
  capacity:
    storage: 1Gi
  accessModes: ["ReadWriteMany"]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: ""
  mountOptions:
    - nfsvers=4
  nfs:
    server: __NFS_IP__
    path: /
