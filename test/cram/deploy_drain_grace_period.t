`service.drain_grace_period` no longer does anything: a blue-green deploy stops
the old container while it is still attached to the network and waits for no
drain. A manifest that still sets it is refused when it is read, naming the
field, and nothing is deployed.

What is stubbed here is the box: the stub answers the orchestrator listing and
the deploy, and keeps the deploy's stdin in payload.json, so a deploy that was
sent would leave the file behind. The fixtures are
removed first so the file is re-runnable in a directory a previous run has
already written to.

  $ ROOT="$PWD"
  $ rm -f payload.json
  $ mkdir -p "$ROOT/bin"
  $ cat > "$ROOT/bin/ssh" <<'STUB'
  > #!/bin/sh
  > while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
  > shift
  > case "$1" in
  >   'docker ps -a --filter name=^/bondi-orchestrator$'*)
  >     echo 'mlopez1506/bondi-server:0.23.0' ;;
  >   'docker exec -i bondi-orchestrator bondi-server deploy')
  >     cat > "$DEPLOY_PAYLOAD_LOG"
  >     echo 'deployed' ;;
  >   *) : ;;
  > esac
  > STUB
  $ chmod +x "$ROOT/bin/ssh"
  $ export PATH="$ROOT/bin:$PATH"
  $ export DEPLOY_PAYLOAD_LOG="$ROOT/payload.json"

  $ cat > bondi.yaml <<EOF
  > service:
  >   name: web
  >   image: acme/web
  >   port: 8080
  >   env_vars: {}
  >   deployment_strategy: blue-green
  >   drain_grace_period: 5
  >   servers:
  >     - ip_address: 127.0.0.1
  >       ssh:
  >         user: deploy
  > bondi_server:
  >   version: "0.23.0"
  > traefik:
  >   domain_name: web.example.com
  >   image: traefik:v3.6.8
  >   acme_email: ops@example.com
  > EOF

The deploy is refused, naming the field, on stderr like every other refusal
of the file.

  $ bondi-client deploy web:v1 2>&1
  Deployment process initiated...
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  service.drain_grace_period: it is no longer read. A blue-green deploy stops the old container while it is still attached to the network, and waits for no drain. Remove the line.
  [1]

Stdout carries no refusal; stderr carries the one naming the field.

  $ bondi-client deploy web:v1 2>/dev/null
  Deployment process initiated...
  [1]
  $ bondi-client deploy web:v1 >/dev/null
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  service.drain_grace_period: it is no longer read. A blue-green deploy stops the old container while it is still attached to the network, and waits for no drain. Remove the line.
  [1]

Nothing was sent to the box.

  $ test -e payload.json
  [1]

With the line removed the same manifest deploys, and the stub keeps the payload,
so the absence above was the refusal and not a stub that never records.

  $ grep -v drain_grace_period bondi.yaml > bondi.next && mv bondi.next bondi.yaml
  $ bondi-client deploy web:v1 2>&1
  Deployment process initiated...
  Deploying to server: 127.0.0.1
  Deployment initiated on server 127.0.0.1
  $ grep -c '"service_name":"web"' payload.json
  1
