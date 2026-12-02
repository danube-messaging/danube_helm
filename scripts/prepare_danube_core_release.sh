#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: prepare_danube_core_release.sh [options]

Prepares external client access on a Kubernetes cluster (e.g. Kind) by:
  1. Creating the namespace
  2. Installing the danube-envoy gRPC proxy chart
  3. Discovering the proxy address (NodePort + Node IP)
  4. Printing (or running with --install) the zero-YAML `helm install danube-core` command

Options:
  -n, --namespace          Kubernetes namespace (default: danube)
  -r, --release-name       danube-core release name (default: danube-core)
  -c, --core-chart         danube-core chart path or OCI URL (default: ./charts/danube-core)
  -e, --envoy-chart        danube-envoy chart path or OCI URL (default: ./charts/danube-envoy)
  -f, --values-file        Values file for danube-core (default: ./charts/danube-core/examples/values-minimal.yaml)
      --install            Install danube-core immediately instead of only printing the command
      --no-create-namespace  Skip creating the namespace
      --skip-envoy         Skip installing danube-envoy (already installed)
  -h, --help               Show this help message

Examples:
  ./scripts/prepare_danube_core_release.sh
  ./scripts/prepare_danube_core_release.sh --install
  ./scripts/prepare_danube_core_release.sh \
    -e oci://ghcr.io/danube-messaging/charts/danube-envoy \
    -c oci://ghcr.io/danube-messaging/charts/danube-core --install
USAGE
}

NAMESPACE="danube"
RELEASE_NAME="danube-core"
CORE_CHART="./charts/danube-core"
ENVOY_CHART="./charts/danube-envoy"
VALUES_FILE="./charts/danube-core/examples/values-minimal.yaml"
CREATE_NAMESPACE="true"
SKIP_ENVOY="false"
DO_INSTALL="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace)
      NAMESPACE="$2"
      shift 2
      ;;
    -r|--release-name)
      RELEASE_NAME="$2"
      shift 2
      ;;
    -c|--core-chart)
      CORE_CHART="$2"
      shift 2
      ;;
    -e|--envoy-chart)
      ENVOY_CHART="$2"
      shift 2
      ;;
    -f|--values-file)
      VALUES_FILE="$2"
      shift 2
      ;;
    --install)
      DO_INSTALL="true"
      shift
      ;;
    --no-create-namespace)
      CREATE_NAMESPACE="false"
      shift
      ;;
    --skip-envoy)
      SKIP_ENVOY="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [[ "$CREATE_NAMESPACE" == "true" ]]; then
  echo "==> Ensuring namespace '$NAMESPACE' exists..."
  kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
fi

if [[ "$SKIP_ENVOY" == "false" ]]; then
  echo "==> Installing danube-envoy from '$ENVOY_CHART'..."
  helm upgrade --install danube-envoy "$ENVOY_CHART" -n "$NAMESPACE"
  echo "==> Waiting for envoy proxy pod to be ready..."
  kubectl wait --for=condition=ready pod -l app.kubernetes.io/name=danube-envoy \
    -n "$NAMESPACE" --timeout=120s
fi

echo "==> Discovering proxy address..."
PROXY_PORT=$(kubectl get svc danube-envoy -n "$NAMESPACE" \
  -o jsonpath='{.spec.ports[?(@.name=="grpc")].nodePort}')
NODE_IP=$(kubectl get nodes \
  -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')

if [[ -z "$PROXY_PORT" || -z "$NODE_IP" ]]; then
  echo "Error: could not discover NodePort proxy address (PROXY_PORT=$PROXY_PORT, NODE_IP=$NODE_IP)." >&2
  exit 1
fi

PROXY_URL="http://${NODE_IP}:${PROXY_PORT}"
echo "    Proxy URL: ${PROXY_URL}"

VALUES_FLAG=()
if [[ -n "$VALUES_FILE" && -f "$VALUES_FILE" ]]; then
  VALUES_FLAG=(-f "$VALUES_FILE")
fi

if [[ "$DO_INSTALL" == "true" ]]; then
  echo "==> Installing $RELEASE_NAME..."
  helm upgrade --install "$RELEASE_NAME" "$CORE_CHART" -n "$NAMESPACE" \
    "${VALUES_FLAG[@]}" \
    --set broker.externalAccess.connectUrl="$PROXY_URL"
else
  cat <<EOF

Preparation complete. Run the following command to install Danube:

  helm install $RELEASE_NAME $CORE_CHART -n $NAMESPACE \\
EOF
  if [[ ${#VALUES_FLAG[@]} -gt 0 ]]; then
    echo "    -f $VALUES_FILE \\"
  fi
  cat <<EOF
    --set broker.externalAccess.connectUrl="$PROXY_URL"

Test from your host with:
  danube produce /default/test --endpoint "$PROXY_URL" -m "Hello from Danube" -c 5
EOF
fi
