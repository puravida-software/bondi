A bondi.yaml declaring settings Bondi no longer reads is refused when it is
read, naming every one of them, so the operator removes them all in one pass.
Exit 1, no host contacted, and the values written beside them never printed.

  $ ROOT="$PWD"

The stub records every SSH call, so the absence of one can be asserted.

  $ mkdir -p "$ROOT/bin"
  $ cat > "$ROOT/bin/ssh" <<'STUB'
  > #!/bin/sh
  > while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
  > shift
  > printf '%s\n' "$1" >> "$SSH_ARGV_LOG"
  > cat > /dev/null
  > STUB
  $ chmod +x "$ROOT/bin/ssh"
  $ export PATH="$ROOT/bin:$PATH"
  $ export SSH_ARGV_LOG="$ROOT/ssh-argv.log"
  $ : > "$SSH_ARGV_LOG"

All four retired settings, one of them holding a value shaped like a secret.

  $ rm -rf retired && mkdir retired && cd retired
  $ cat > bondi.yaml <<'EOF'
  > bondi_server:
  >   version: "0.32.0"
  >   bind_address: 0.0.0.0
  >   api_token: "s3cr&t<\"\\x"
  > service:
  >   name: web
  >   image: acme/web
  >   env_vars: {}
  >   drain_grace_period: 5
  >   servers:
  >     - ip_address: 127.0.0.1
  >       port: 22
  >       ssh:
  >         user: deploy
  > EOF

Stdout is set aside: the sentence is on stderr.

  $ bondi-client deploy web:v1 > /dev/null
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  bondi_server.bind_address: it is no longer read. The orchestrator serves nothing over the network, so there is no socket to bind. Remove the line.
  bondi_server.api_token: it is no longer read. The orchestrator serves nothing over the network, so there is no request to authenticate. Remove the line, and rotate the value if it was ever a real secret -- a credential that sat in a configuration file is compromised whether or not anything still reads it.
  service.drain_grace_period: it is no longer read. A blue-green deploy stops the old container while it is still attached to the network, and waits for no drain. Remove the line.
  service.servers[0].port: it is no longer read. Nothing dials the orchestrator's port any more, and this was never the SSH port. Remove the line. This is not the port under service, which is the port your own container listens on and is read on every deploy.
  [1]

No host was asked anything.

  $ wc -l < "$SSH_ARGV_LOG"
  0

With the four lines removed, the same manifest reads. The run stops at the
target, which this manifest does not declare, so the read ran to the end.

  $ sed -i '/bind_address\|api_token\|drain_grace_period\|port: 22/d' bondi.yaml
  $ cat bondi.yaml
  bondi_server:
    version: "0.32.0"
  service:
    name: web
    image: acme/web
    env_vars: {}
    servers:
      - ip_address: 127.0.0.1
        ssh:
          user: deploy
  $ bondi-client deploy other:v1 > /dev/null
  Unknown deployment target: other
  [1]

Deploying the service it does declare reaches the box, so the empty log above
is the refusal's doing and not a stub that is never called. Only the log is
read: the stub answers nothing, so the run fails on the box.

  $ bondi-client deploy web:v1 > /dev/null 2>&1
  [1]
  $ test -s "$SSH_ARGV_LOG" && echo asked
  asked

A retired key is named whatever else is wrong with the file. An unquoted
placeholder cannot be read as YAML, and used to be refused first, as a field
that takes a literal, on the very line the operator must delete.

  $ cat > bondi.yaml <<'EOF2'
  > bondi_server:
  >   version: "0.32.0"
  > service:
  >   name: web
  >   image: acme/web
  >   env_vars: {}
  >   servers:
  >     - ip_address: 127.0.0.1
  >       port: {{ORCH_PORT}}
  >       ssh:
  >         user: deploy
  > EOF2
  $ bondi-client deploy web:v1 > /dev/null
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  service.servers[0].port: it is no longer read. Nothing dials the orchestrator's port any more, and this was never the SSH port. Remove the line. This is not the port under service, which is the port your own container listens on and is read on every deploy.
  [1]

The same holds for a quoted token beside an unrelated unquoted placeholder.

  $ cat > bondi.yaml <<'EOF2'
  > bondi_server:
  >   version: "0.32.0"
  >   api_token: "{{T}}"
  >   extra: {{Y}}
  > service:
  >   name: web
  >   image: acme/web
  >   env_vars: {}
  >   servers:
  >     - ip_address: 127.0.0.1
  >       ssh:
  >         user: deploy
  > EOF2
  $ bondi-client deploy web:v1 > /dev/null 2>&1
  [1]
  $ bondi-client deploy web:v1 2>&1 >/dev/null | grep -c "^bondi_server.api_token: it is no longer read"
  1
