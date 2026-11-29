An orchestrator older than the release that added `bondi-server unschedule`
has no way to take a cron job off the box, so setup never asks it to. It names
the release that can, removes nothing, and goes on. A real box is not reached
from here: setup runs over SSH, and the stub below stands in for the host.

  $ ROOT="$PWD"
  $ rm -rf box ssh-argv.log old.log
  $ mkdir -p "$ROOT/box"
  $ export BOX="$ROOT/box"

  $ mkdir -p "$ROOT/bin"
  $ cat > "$ROOT/bin/ssh" <<'STUB'
  > #!/bin/sh
  > while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
  > shift
  > printf '%s\n' "$1" >> "$SSH_ARGV_LOG"
  > cat > /dev/null
  > case "$1" in
  >   'docker pull '*)
  >     ref=$(printf '%s\n' "$1" | sed "s/^docker pull '\(.*\)'\$/\1/")
  >     printf '%s: Pulling from %s\n' "${ref##*:}" "${ref%:*}"
  >     printf 'Digest: sha256:66a6306db78bf2dbf3487f293aa8d6990d8e506fdffab9cc43fe422becf886e4\n'
  >     printf 'Status: Image is up to date for %s\n%s\n' "$ref" "$ref" ;;
  >   *BONDI_NETWORK_PRESENT*) echo BONDI_NETWORK_PRESENT ;;
  >   *BONDI_ACME_PRESENT*) echo 'BONDI_ACME_PRESENT root:root 600' ;;
  >   'docker --version') echo 'Docker version 27.0.0, build deadbeef' ;;
  >   'curl --version') echo 'curl 8.5.0 (x86_64-pc-linux-gnu) libcurl/8.5.0' ;;
  >   *BONDI_CRON_DOCKER_PRESENT*) echo 'BONDI_CRON_DOCKER_PRESENT /usr/bin/docker' ;;
  >   *'name=^/bondi-orchestrator$'*'{{.State}}'*) : ;;
  >   'attempt=0; while'*) : ;;
  >   *'bondi-server check'*) echo '{"ready":true,"probes":[]}' ;;
  >   'docker logs --tail'*) echo 'bondi check: diagnostic sink is writable' ;;
  >   *'RestartPolicy'*) echo unless-stopped ;;
  >   *'/var/spool/cron/crontabs/root'*)
  >     echo BONDI_CRONTAB_CONTENTS
  >     cat "$BOX/crontab"
  >     echo BONDI_CRONTAB_END ;;
  >   *BONDI_CRON_PAYLOAD_LISTED*)
  >     echo BONDI_CRON_PAYLOAD_LISTED
  >     echo /etc/bondi/cron/old/run.json
  >     echo /etc/bondi/cron/old/env
  >     echo /etc/bondi/cron/kept/run.json
  >     echo /etc/bondi/cron/kept/env
  >     echo BONDI_CRON_PAYLOAD_END ;;
  >   # Answered as the orchestrator would, so a removal sent here is a removal
  >   # that went through and not a run failing for a reason no fixture chose.
  >   *'bondi-server unschedule'*)
  >     echo '{"removed":[{"job":"old","line_removed":true,"files_removed":true}]}' ;;
  >   *'bondi-server status'*) echo 'this fixture does not answer the report' >&2; exit 1 ;;
  >   *) : ;;
  > esac
  > STUB
  $ chmod +x "$ROOT/bin/ssh"
  $ export PATH="$ROOT/bin:$PATH"
  $ export SSH_ARGV_LOG="$ROOT/ssh-argv.log"

`kept` is declared and `old` is not, and the orchestrator setup converges to
is 0.32.0.

  $ cat > bondi.yaml <<'EOF'
  > service:
  >   name: my-service
  >   image: acme/app
  >   port: 8080
  >   env_vars: {}
  >   servers:
  >     - ip_address: 127.0.0.1
  >       port: 9
  >       ssh:
  >         user: deploy
  >         private_key_contents: "not-a-real-key"
  >         private_key_pass: ""
  > traefik:
  >   domain_name: app.example.com
  >   image: traefik:v3.6.8
  >   acme_email: ops@example.com
  > bondi_server:
  >   version: "0.32.0"
  > cron_jobs:
  >   - name: kept
  >     image: example.com/kept
  >     schedule: "0 3 * * *"
  >     server:
  >       ip_address: 127.0.0.1
  >       port: 9
  >       ssh:
  >         user: deploy
  >         private_key_contents: "not-a-real-key"
  >         private_key_pass: ""
  > EOF

The section holds `old` beside `kept`.

  $ cat > "$BOX/crontab" <<'EOF'
  > # BEGIN BONDI CRON
  > 0 4 * * * docker exec bondi-orchestrator sh -c 'bondi-server run < /etc/bondi/cron/old/run.json'
  > 0 3 * * * docker exec bondi-orchestrator sh -c 'bondi-server run < /etc/bondi/cron/kept/run.json'
  > # END BONDI CRON
  > EOF
  $ : > "$SSH_ARGV_LOG"
  $ bondi-client setup < /dev/null > old.log 2>&1
  $ echo $?
  0

The line names `old` and the release that removes it, no line of the crontab
reached the output, and no removal was sent.

  $ grep -F -- 'nothing was removed' old.log
  nothing was removed from server 127.0.0.1, where bondi.yaml no longer declares cron job old: bondi.yaml asks for bondi-server 0.32.0, but setup removes the cron jobs bondi.yaml no longer declares by running 'bondi-server unschedule' inside the orchestrator, which requires 0.33.0 or later. An older server has no such subcommand and refuses it, so the jobs would stay on the box and keep firing. Set bondi_server.version in bondi.yaml to 0.33.0 or later, run bondi setup, then confirm the removal it lists.
  $ grep -F -- 'nothing was removed' old.log | grep -c -F -- '0.33.0'
  1
  $ grep -c -F -- 'unschedule' ssh-argv.log
  0
  [1]
  $ grep -c -F -- 'bondi-server run <' old.log
  0
  [1]
