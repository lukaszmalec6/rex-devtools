#!/bin/sh
# UI dev server for compose.yaml (Angular + Nx).
# Runs in the node container, cwd = /workspace (the UI repo). Mark it executable: chmod +x.
set -e

# node_modules is a named volume (Linux binaries). Install only when package-lock.json changes.
if ! cmp -s package-lock.json node_modules/.installed-package-lock.json; then
  echo "[ui] package-lock.json changed: npm ci"
  npm ci
  cp package-lock.json node_modules/.installed-package-lock.json
fi

# A killed container leaves Nx "task running" records. The next serve waits forever
# ("Waiting for ... in another nx process"). Only this container runs nx: clear them.
rm -rf .nx/workspace-data

# OPTIONAL (Kendo UI only): activate the license from /root/.telerik. Run after npm ci.
# Enable this line and the ~/.telerik mount in compose.yaml together.
# npx kendo-ui-license activate

# --poll: file events from the macOS host do not reach the podman VM.
# --host=0.0.0.0: reach the server from the host.
# Replace <nx-project> and <configuration>. Drop -c if the project has none.
exec npx nx serve <nx-project> -c <configuration> --host=0.0.0.0 --poll=1000 --proxyConfig=/dev-ui/proxy.conf.json
