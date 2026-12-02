# Danube Helm Charts

Modular OCI Helm charts for deploying [Danube](https://github.com/danube-messaging/danube) (`v0.18.0+`) on Kubernetes with zero broker YAML ConfigMaps.

## Charts

| Chart | OCI Reference | Description |
|-------|---------------|-------------|
| **[danube-core](charts/danube-core/)** | `oci://ghcr.io/danube-messaging/charts/danube-core` | Danube cluster (`StatefulSet` with embedded Raft, PDB, optional Prometheus/ServiceMonitor, optional `danube apply` hook) |
| **[danube-ui](charts/danube-ui/)** | `oci://ghcr.io/danube-messaging/charts/danube-ui` | `danube console` backend (REST API + `/mcp`) and optional React web dashboard |
| **[danube-envoy](charts/danube-envoy/)** | `oci://ghcr.io/danube-messaging/charts/danube-envoy` | Envoy gRPC proxy for routing external clients to the owning broker |
| **[danube-connector](charts/danube-connector/)** | `oci://ghcr.io/danube-messaging/charts/danube-connector` | Generic chart for deploying Danube source and sink connectors |

## Prerequisites

- Kubernetes 1.21+
- Helm 3.8+ (for OCI chart support)

## Quick Start (1-Command Install)

Deploy a 3-node Danube cluster directly from GHCR — no ConfigMaps or values files required:

```sh
helm install danube-core oci://ghcr.io/danube-messaging/charts/danube-core \
  -n danube --create-namespace
```

For a single-node dev/CI setup:

```sh
helm install danube-core oci://ghcr.io/danube-messaging/charts/danube-core \
  -n danube --create-namespace \
  --set broker.replicaCount=1 \
  --set prometheus.enabled=false
```

Wait for pods and test with the `danube` CLI bundled inside every pod:

```sh
kubectl get pods -n danube -w
kubectl exec -n danube danube-core-broker-0 -- danube cluster status
kubectl exec -n danube danube-core-broker-0 -- danube produce /default/test -m "Hello from Danube" -c 5
kubectl exec -n danube danube-core-broker-0 -- danube consume /default/test -s test-sub --limit 5
```

## Optional Add-Ons

### Web Dashboard + MCP Endpoint (`danube-ui`)

```sh
helm install danube-ui oci://ghcr.io/danube-messaging/charts/danube-ui -n danube
kubectl port-forward -n danube svc/danube-ui-console 8080:8080 &
kubectl port-forward -n danube svc/danube-ui-frontend 8081:80 &
```

- Web dashboard: **http://localhost:8081**
- Streamable HTTP MCP server for AI agents: **http://localhost:8080/mcp**

### External gRPC Access (`danube-envoy`)

If clients run **outside** Kubernetes (and cannot resolve pod DNS names), install `danube-envoy` and pass its address via `broker.externalAccess.connectUrl`:

```sh
helm install danube-envoy oci://ghcr.io/danube-messaging/charts/danube-envoy -n danube

PROXY_PORT=$(kubectl get svc danube-envoy -n danube -o jsonpath='{.spec.ports[?(@.name=="grpc")].nodePort}')
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')

helm upgrade danube-core oci://ghcr.io/danube-messaging/charts/danube-core -n danube \
  --reuse-values \
  --set broker.externalAccess.connectUrl="http://${NODE_IP}:${PROXY_PORT}"
```

Or run `./scripts/prepare_danube_core_release.sh --install` from a local clone to automate the Envoy + Kind setup.

For the full Kind walkthrough, see **[setup_local_machine.md](setup_local_machine.md)**.

## Common Configuration Patterns

### Customize Broker Replicas or Resources

```sh
helm upgrade danube-core oci://ghcr.io/danube-messaging/charts/danube-core -n danube \
  --reuse-values \
  --set broker.resources.requests.memory=2Gi \
  --set broker.resources.limits.memory=4Gi
```

### Dedicated WAL Disk & ServiceMonitor

```sh
helm install danube-core oci://ghcr.io/danube-messaging/charts/danube-core -n danube \
  --set broker.wal.persistence.enabled=true \
  --set prometheus.enabled=false \
  --set prometheus.serviceMonitor.enabled=true
```

### Use Custom Envoy Configuration

```sh
kubectl create configmap my-envoy-config \
  --from-file=envoy.yaml=my-envoy.yaml -n danube

helm install danube-envoy oci://ghcr.io/danube-messaging/charts/danube-envoy -n danube \
  --set existingConfigMap=my-envoy-config
```

## Uninstallation

```sh
helm uninstall danube-ui -n danube     # if installed
helm uninstall danube-core -n danube
helm uninstall danube-envoy -n danube  # if installed
kubectl delete namespace danube
```

## Troubleshooting

```sh
kubectl get pods -n danube
kubectl logs -l app.kubernetes.io/component=broker -n danube
kubectl logs -l app.kubernetes.io/component=console -n danube
kubectl logs -l app.kubernetes.io/name=danube-envoy -n danube
```

## License

This Helm chart repository is licensed under the Apache 2.0 License. See the [LICENSE](LICENSE) file for more details.
