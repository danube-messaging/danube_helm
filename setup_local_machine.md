# Setup Danube on a Local Kubernetes Cluster (Kind)

This guide deploys Danube (`v0.18.0+`) on a local [Kind](https://kind.sigs.k8s.io/) cluster with zero broker YAML ConfigMaps.

Choose the path that matches how you want to test:
- **Path A (Fastest)**: 1-command install of `danube-core` and test with the `danube` CLI inside the pods or via `kubectl port-forward`.
- **Path B (External clients)**: add `danube-envoy` so producers/consumers running on your host can reach every broker directly.

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/)
- [Kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation)
- [kubectl](https://kubernetes.io/docs/tasks/tools/)
- [Helm](https://helm.sh/docs/intro/install/) (3.8+)
- Optional: the [danube](https://github.com/danube-messaging/danube/releases) binary on your host

## 1. Create a Kind Cluster

```bash
kind create cluster
kubectl cluster-info --context kind-kind
```

## 2. Deploy Danube

### Path A: One-Command Install (recommended for quick testing)

```bash
helm install danube-core ./charts/danube-core \
  -n danube --create-namespace \
  -f ./charts/danube-core/examples/values-minimal.yaml
```

> Or install directly from GHCR without cloning this repo:
> ```bash
> helm install danube-core oci://ghcr.io/danube-messaging/charts/danube-core -n danube --create-namespace
> ```

Wait for the 3 broker pods and Prometheus pod:

```bash
kubectl get pods -n danube -w
```

Verify Raft and broker registration:

```bash
kubectl exec -n danube danube-core-broker-0 -- danube cluster status
kubectl exec -n danube danube-core-broker-0 -- danube broker list
```

Test produce/consume inside the cluster:

```bash
# Terminal 1 — consume
kubectl exec -it -n danube danube-core-broker-0 -- danube consume /default/test_topic -s test_sub

# Terminal 2 — produce
kubectl exec -n danube danube-core-broker-0 -- danube produce /default/test_topic -m "Hello from Danube" -c 5
```

Or manage from your local machine via port-forward:

```bash
kubectl port-forward -n danube danube-core-broker-0 6650:6650
danube cluster status
```

### Path B: External Client Access via Envoy Proxy

If you want applications or `danube` on your host machine to connect without `port-forward`, install `danube-envoy` first and pass its NodePort address to `danube-core`.

> **Shortcut**: run `./scripts/prepare_danube_core_release.sh --install` to automate steps 1–3 below.

1. **Install the Envoy proxy:**

   ```bash
   kubectl create namespace danube
   helm install danube-envoy ./charts/danube-envoy -n danube
   kubectl wait --for=condition=ready pod -l app.kubernetes.io/name=danube-envoy -n danube --timeout=120s
   ```

2. **Discover the proxy address:**

   ```bash
   PROXY_PORT=$(kubectl get svc danube-envoy -n danube \
     -o jsonpath='{.spec.ports[?(@.name=="grpc")].nodePort}')
   NODE_IP=$(kubectl get nodes \
     -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
   echo "Proxy URL: http://${NODE_IP}:${PROXY_PORT}"
   ```

3. **Install `danube-core` with `--connect-url`:**

   ```bash
   helm install danube-core ./charts/danube-core -n danube \
     -f ./charts/danube-core/examples/values-minimal.yaml \
     --set broker.externalAccess.connectUrl="http://${NODE_IP}:${PROXY_PORT}"
   ```

4. **Produce and consume from your host:**

   ```bash
   # Terminal 1 — consume
   danube consume /default/test_topic -s test_sub --endpoint "http://${NODE_IP}:${PROXY_PORT}"

   # Terminal 2 — produce
   danube produce /default/test_topic -m "Hello from Danube" -c 5 --endpoint "http://${NODE_IP}:${PROXY_PORT}"
   ```

## 3. Add the Web Dashboard & MCP Server (optional)

`danube-ui` runs `danube console` (serving `/ui/v1/...` and Streamable HTTP MCP at `/mcp`) alongside the web dashboard:

```bash
helm install danube-ui ./charts/danube-ui -n danube
kubectl get pods -n danube -l app.kubernetes.io/name=danube-ui
```

Forward both ports locally:

```bash
kubectl port-forward -n danube svc/danube-ui-console 8080:8080 &
kubectl port-forward -n danube svc/danube-ui-frontend 8081:80 &
```

- Web dashboard: **http://localhost:8081**
- MCP endpoint for AI agents: **http://localhost:8080/mcp**

## 4. Access Prometheus (optional)

```bash
kubectl port-forward svc/danube-core-prometheus 9090:9090 -n danube
```

Open **http://localhost:9090** in your browser.

## How Proxy Mode Works

- Each broker advertises its per-pod headless FQDN internally (`danube-core-broker-0.danube-core-broker-headless.danube.svc.cluster.local:6650`) and the shared Envoy address as `connect_url`.
- External clients connect to Envoy (`connect_url`) and perform a topic lookup (round-robined to any broker).
- On subsequent gRPC calls, clients send an `x-danube-broker-url` header with the owning broker's internal FQDN; Envoy's Dynamic Forward Proxy resolves it and routes straight to the right pod.

## Troubleshooting

### Envoy proxy not routing correctly

Enable debug logging temporarily:

```bash
kubectl exec deployment/danube-envoy -n danube -- \
  wget -qO- "http://localhost:9901/logging?level=debug"
```

Check logs for `cluster '...' match for URL` lines, then revert with `level=info`.

## Cleanup

```bash
helm uninstall danube-ui -n danube     # if installed
helm uninstall danube-core -n danube
helm uninstall danube-envoy -n danube  # if installed
kubectl delete namespace danube
kind delete cluster
```
