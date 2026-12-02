# Danube Core Helm Chart

Deploys a [Danube](https://github.com/danube-messaging/danube) messaging cluster on Kubernetes (`v0.18.0+`) using the unified `ghcr.io/danube-messaging/danube` image and `danube up cluster` flags.

**Zero broker YAML ConfigMaps** are required — node settings are passed directly as CLI flags, and cluster-wide settings (tiered storage, WAL retention, load manager, topics) are managed live with `danube cluster ...` or declaratively with `danube apply`.

## Components

- **Danube Brokers** (`StatefulSet`): embedded Raft consensus (`openraft`), client/admin gRPC (`6650`), Raft transport (`7650`), and Prometheus metrics (`9040`), with `terminationGracePeriodSeconds: 35` above Danube's 25s SIGTERM drain deadline.
- **PodDisruptionBudget** (automatic when `broker.replicaCount > 1`): protects Raft quorum during voluntary disruptions (`maxUnavailable: 1`).
- **Prometheus** (optional, enabled by default) or **ServiceMonitor** (optional, for Prometheus Operator).
- **Desired-State Hook** (optional `post-install,post-upgrade` Job): runs `danube apply -f` to reconcile namespaces, topics, storage, and load manager settings.

## Prerequisites

- Kubernetes 1.21+
- Helm 3.8+ (for OCI registry pulls)

## Quick Start

### Three-node cluster (default)

```bash
helm install danube-core oci://ghcr.io/danube-messaging/charts/danube-core \
  -n danube --create-namespace
```

### Single-node cluster (dev / CI)

```bash
helm install danube-core oci://ghcr.io/danube-messaging/charts/danube-core \
  -n danube --create-namespace \
  --set broker.replicaCount=1 \
  --set prometheus.enabled=false
```

### Verify and test inside the cluster

The container ships the unified `danube` binary:

```bash
kubectl exec -n danube danube-core-broker-0 -- danube cluster status
kubectl exec -n danube danube-core-broker-0 -- danube broker list

# Terminal 1: consume
kubectl exec -it -n danube danube-core-broker-0 -- danube consume /default/test -s test-sub

# Terminal 2: produce
kubectl exec -n danube danube-core-broker-0 -- danube produce /default/test -m "Hello from Danube" -c 5
```

### Manage from your machine

```bash
kubectl port-forward -n danube danube-core-broker-0 6650:6650
danube cluster status
danube apply -f desired_state.yaml
```

## External Access with Envoy

External clients cannot resolve Kubernetes pod DNS names directly. Install `danube-envoy` and pass its address via `broker.externalAccess.connectUrl`:

```bash
helm install danube-envoy oci://ghcr.io/danube-messaging/charts/danube-envoy -n danube
# Discover the proxy address (NodePort or LoadBalancer), then:
helm upgrade danube-core oci://ghcr.io/danube-messaging/charts/danube-core -n danube \
  --reuse-values \
  --set broker.externalAccess.connectUrl="http://${NODE_IP}:${PROXY_PORT}"
```

## Declarative Desired State (`danube apply`)

Set `desiredState.enabled: true` and supply `desiredState.manifest` to automatically reconcile namespaces, topics, tiered storage, write buffers, and load manager settings after install/upgrade:

```yaml
desiredState:
  enabled: true
  manifest: |
    namespaces:
      - agents
    topics:
      - name: /agents/tasks
        intent: task_queue
        partitions: 6
    load_manager:
      assignment_strategy: weighted_load
      failover_delay_seconds: 32
      rebalancing:
        enabled: true
        aggressiveness: balanced
```

## Values Reference

### Broker

| Parameter | Description | Default |
|-----------|-------------|---------|
| `broker.replicaCount` | `1` for `--single-node`, `3+` for Raft `--seed-nodes` | `3` |
| `broker.image.repository` | Unified Danube container image | `ghcr.io/danube-messaging/danube` |
| `broker.image.tag` | Image tag (defaults to `v<appVersion>`) | `""` |
| `broker.image.pullPolicy` | Image pull policy | `IfNotPresent` |
| `broker.role` | Node workload role (`all`, `broker`, `lakehouse`) | `"all"` |
| `broker.terminationGracePeriodSeconds` | Pod termination grace period (must exceed 25s drain deadline) | `35` |
| `broker.ports.client` | Client + admin shared gRPC port | `6650` |
| `broker.ports.admin` | Optional separate `--admin-listen` port | `null` |
| `broker.ports.prometheus` | Prometheus metrics port | `9040` |
| `broker.ports.raft` | Raft transport port | `7650` |
| `broker.service.type` | Cluster service type | `ClusterIP` |
| `broker.externalAccess.connectUrl` | External proxy/ingress URL (`--connect-url`) | `""` |
| `broker.auth.mode` | Auth mode (`none`, `tls`, `auto-tls`) | `"none"` |
| `broker.auth.tls.secretName` | Secret with `tls.crt`, `tls.key`, `ca.crt` (when `mode=tls`) | `""` |
| `broker.auth.jwt.existingSecret` | Existing Secret for `DANUBE_JWT_SECRET` | `""` |
| `broker.auth.superAdmins` | List of JWT subjects (`--super-admin`) | `[]` |
| `broker.persistence.enabled` | Persist `--data-dir` on a PVC | `true` |
| `broker.persistence.size` | Data PVC size | `10Gi` |
| `broker.persistence.storageClass` | Data PVC storageClass | `""` |
| `broker.wal.persistence.enabled` | Mount a separate PVC for `--wal-dir` | `false` |
| `broker.wal.persistence.size` | WAL PVC size | `10Gi` |
| `broker.podDisruptionBudget.enabled` | Create PDB when `replicaCount > 1` | `true` |
| `broker.podDisruptionBudget.maxUnavailable` | Max unavailable broker pods | `1` |
| `broker.extraArgs` | Extra CLI flags appended to `danube up cluster` | `[]` |
| `broker.extraEnv` | Extra container environment variables | `[]` |
| `broker.extraEnvFrom` | Extra `envFrom` sources (e.g. S3 credential Secrets) | `[]` |

### Prometheus & ServiceMonitor

| Parameter | Description | Default |
|-----------|-------------|---------|
| `prometheus.enabled` | Deploy bundled Prometheus | `true` |
| `prometheus.scrapeInterval` | Scrape interval | `5s` |
| `prometheus.serviceMonitor.enabled` | Create Prometheus Operator `ServiceMonitor` | `false` |

### Desired State Hook

| Parameter | Description | Default |
|-----------|-------------|---------|
| `desiredState.enabled` | Run post-install/upgrade `danube apply` Job | `false` |
| `desiredState.prune` | Pass `--prune` to `danube apply` | `false` |
| `desiredState.force` | Pass `--force` to `danube apply` | `false` |
| `desiredState.manifest` | YAML desired-state manifest | `""` |

## Scaling & Operations

### Scale up (e.g., 3 → 5 brokers)

New StatefulSet pods beyond the initial seed list use `--seed-nodes` for peer discovery and enter join mode if a Raft leader already exists. To make a joining pod's admin port reachable before it joins Raft, enable a separate admin port (for example `--set broker.ports.admin=50051`) and add the new node:

```bash
helm upgrade danube-core oci://ghcr.io/danube-messaging/charts/danube-core -n danube \
  --reuse-values --set broker.replicaCount=5

kubectl exec -n danube danube-core-broker-0 -- \
  danube cluster node add --node-addr http://danube-core-broker-3.danube-core-broker-headless.danube.svc.cluster.local:50051
kubectl exec -n danube danube-core-broker-0 -- \
  danube cluster node promote --node-id <NODE_ID>
```

### Scale down (e.g., 5 → 3 brokers)

Remove nodes from Raft membership **before** reducing `replicaCount`:

```bash
kubectl exec -n danube danube-core-broker-0 -- danube cluster node remove --node-id <NODE_ID>
helm upgrade danube-core oci://ghcr.io/danube-messaging/charts/danube-core -n danube \
  --reuse-values --set broker.replicaCount=3
```

## Examples

- [`examples/values-single-node.yaml`](examples/values-single-node.yaml) — single-pod dev/CI setup
- [`examples/values-minimal.yaml`](examples/values-minimal.yaml) — lightweight 3-node Kind setup
- [`examples/values-production.yaml`](examples/values-production.yaml) — HA 3-node cluster with TLS, WAL PVC, PDB, and ServiceMonitor
