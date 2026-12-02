# AGENTS.md — Danube Helm Charts (`danube_helm`)

Guidance for coding agents modifying, validating, or releasing charts in this repository.

## Repository Layout

- `charts/danube-core` — Danube cluster (`StatefulSet` with embedded Raft, `PodDisruptionBudget`, optional Prometheus/`ServiceMonitor`, optional `danube apply` `desiredState` hook).
- `charts/danube-ui` — `danube console` backend (REST API `/ui/v1/...` + Streamable HTTP MCP `/mcp`) and optional `danube-admin-ui` Nginx frontend.
- `charts/danube-envoy` — Envoy Dynamic Forward Proxy for external gRPC routing via `x-danube-broker-url`.
- `charts/danube-connector` — Generic chart for Danube source/sink connectors.
- `scripts/prepare_danube_core_release.sh` — Optional zero-ConfigMap Kind/Envoy bootstrap helper.

## Architectural & Chart Contracts

1. **Zero broker YAML ConfigMaps**: Never reintroduce `danube_broker.yml` or broker config ConfigMaps. All node settings are passed as `danube up cluster` flags in `charts/danube-core/templates/broker-statefulset.yaml`.
2. **Unified image & tag convention**:
   - `danube-core` and `danube-ui` (`console`) use `ghcr.io/danube-messaging/danube`.
   - Container tags on GHCR carry a leading `v` (e.g. `v0.18.0`), while `Chart.yaml` `appVersion` uses `"0.18.0"`. Keep the `v`-prefix template helpers (`danube-core.broker.imageTag`, `danube-ui.console.imageTag`).
3. **Cross-namespace DNS**:
   - `--advertised-addr` must always use the full Kubernetes FQDN:
     `$(POD_NAME).<headless-svc>.$(POD_NAMESPACE).svc.cluster.local:<client-port>`.
   - `--seed-nodes` must also use full `.svc.cluster.local` FQDNs when `replicaCount > 1`; use `--single-node` when `replicaCount == 1`.
4. **Graceful shutdown**:
   - `terminationGracePeriodSeconds` must remain `>= 35` (above Danube's 25-second SIGTERM drain deadline).
   - Keep `PodDisruptionBudget` (`maxUnavailable: 1`) enabled by default whenever `broker.replicaCount > 1`.
5. **Ports & `danube console`**:
   - Client, schema registry, and admin gRPC share port `6650` unless `broker.ports.admin` (`--admin-listen`) is explicitly set.
   - `danube-ui` runs `danube console` (not legacy `danube-admin`). Leave `--cors-allow-origin` omitted when `console.config.corsAllowOrigin` is empty so `kubectl port-forward` works without CORS errors.

## Mandatory Local Validation

Run after every chart, template, values, or script change:

```bash
helm lint charts/*
bash -n scripts/prepare_danube_core_release.sh
```

Render all matrix variants (matching `.github/workflows/ci.yml`):

```bash
helm template danube-core charts/danube-core -n danube > /dev/null
helm template danube-core charts/danube-core -n danube -f charts/danube-core/examples/values-single-node.yaml > /dev/null
helm template danube-core charts/danube-core -n danube -f charts/danube-core/examples/values-minimal.yaml > /dev/null
helm template danube-core charts/danube-core -n danube -f charts/danube-core/examples/values-production.yaml > /dev/null
helm template danube-core charts/danube-core -n danube \
  --set broker.externalAccess.connectUrl="http://127.0.0.1:30650" \
  --set broker.wal.persistence.enabled=true \
  --set broker.ports.admin=50051 \
  --set prometheus.serviceMonitor.enabled=true \
  --set desiredState.enabled=true \
  --set 'desiredState.manifest=namespaces:\n  - agents' > /dev/null
helm template danube-ui charts/danube-ui -n danube > /dev/null
helm template danube-ui charts/danube-ui -n danube --set ui.enabled=false --set console.auth.requireAuth=true > /dev/null
helm template danube-envoy charts/danube-envoy -n danube > /dev/null
for f in charts/danube-connector/examples/*.yaml; do
  helm template test-conn charts/danube-connector -f "$f" > /dev/null
done
```

## Live Kind E2E Verification

When validating functional changes against real containers, use an isolated Kind cluster and kubeconfig, and always delete the cluster afterward:

1. **Create cluster**:
   ```bash
   kind create cluster --name danube-helm-test --kubeconfig /tmp/kind-danube-test.kubeconfig
   ```
2. **3-node `danube-core` (`values-minimal.yaml`)**:
   - Install into namespace `danube` with `--wait --timeout 5m`.
   - Verify 3 broker pods + Prometheus are `1/1 Running`.
   - Run `kubectl exec -n danube danube-core-broker-0 -- danube cluster status` (3 voters, elected leader) and `danube broker list` (full headless FQDNs).
   - Verify Prometheus `/api/v1/targets` shows all 3 brokers `up`.
   - Create an `event_stream` topic and verify produce + consume via `kubectl exec`.
3. **`desiredState` hook**:
   - Upgrade with `--set desiredState.enabled=true --set-file desiredState.manifest=...` on a fresh namespace/topic + `load_manager` config; verify Job cleans up (`hook-succeeded`) and resources are applied.
4. **`danube-ui`**:
   - Install `charts/danube-ui` into `danube`.
   - Verify `http://danube-ui-console:8080/ui/v1/health`, `/ui/v1/cluster`, `http://danube-ui-frontend:80/`, and `POST /mcp` with `-H "Host: localhost:8080"`.
5. **`danube-envoy`**:
   - Install `charts/danube-envoy`, discover `NODE_IP:NodePort`, upgrade `danube-core` with `broker.externalAccess.connectUrl="http://${NODE_IP}:${PROXY_PORT}"` (pass `--set desiredState.enabled=false` if topics already exist on `v0.18.0`), and verify produce/consume across a multi-partition topic through `--endpoint "http://${NODE_IP}:${PROXY_PORT}"`.
6. **Single-node mode**:
   - Install `values-single-node.yaml` into a separate namespace (`danube-single`); verify `1/1 Running`, 1 voter leader, no `PodDisruptionBudget`, and produce/consume works.
7. **Cleanup**:
   ```bash
   kind delete cluster --name danube-helm-test
   rm -f /tmp/kind-danube-test.kubeconfig
   ```

## Versioning & OCI Releases

- Keep chart versions in `0.x.y` while Danube itself is pre-`1.0.0` (bump `version` in `Chart.yaml` on every chart change).
- Merging/pushing `charts/**` to `main` triggers `.github/workflows/release.yml`, which is pinned to Helm **`v3.17.3`** (to avoid the Helm `v3.18+`/`v4` GHCR OCI `Tag` regression) and pushes `<chart>-<version>.tgz` to `oci://ghcr.io/danube-messaging/charts` with git tag `<chart>-<version>`.
- Newly created GHCR chart packages default to Private and must be switched to **Public** once in the GitHub organization's Package settings.

## Known Danube `v0.18.0` Caveats

- **`danube apply` re-apply on existing topics**: In Danube `v0.18.0`, `get_topics_for_namespace` omits the leading `/`, so re-running `danube apply` on already-existing topics plans `create_topic` and fails with `AlreadyExists`.
- **`/mcp` Host header check**: `danube console` (`rmcp`) enforces localhost `Host` header validation (`localhost` / `127.0.0.1`), so `/mcp` works over `kubectl port-forward` (`Host: localhost:8080`) and returns `403` when called directly with an internal Service `Host` header.

