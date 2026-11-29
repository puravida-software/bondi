When setup cannot read what a server's crontab holds, it removes nothing on
that server and says why: an unread section is never a section with nothing to
remove. The rest of the run goes on, and exits as it would have without any of
this. A real box is not reached from here: setup runs over SSH, and the stub
below stands in for the host.

  $ ROOT="$PWD"
  $ rm -rf box ssh-argv.log unread.log kept.log
  $ mkdir -p "$ROOT/box"
  $ export BOX="$ROOT/box"

The stub prints the crontab read's whole answer from a file, so the two runs
below differ by that answer alone.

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
  >     cat "$BOX/crontab-answer" ;;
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

`kept` is declared and nothing else is.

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
  >   version: "0.33.0"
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

The host answers that it could not read its crontab spool file.

  $ echo BONDI_CRONTAB_UNREADABLE > "$BOX/crontab-answer"
  $ : > "$SSH_ARGV_LOG"
  $ bondi-client setup < /dev/null > unread.log 2>&1
  $ UNREAD_EXIT=$?

The line says nothing was removed and why, no removal was sent, and the closing
line has no cron job in it.

  $ grep -F -- 'nothing was removed' unread.log
  nothing was removed from server 127.0.0.1: which cron jobs it fires could not be read, because its crontab was not read: the host could not read its crontab spool file, so what it holds is unknown
  $ grep -c -F -- 'unschedule' ssh-argv.log
  0
  [1]
  $ grep -F -- 'setup changed' unread.log
  setup changed on server 127.0.0.1: orchestrator 0.33.0 created

The same box with a section it reads, holding only `kept`: the exit code is
the same.

  $ cat > "$BOX/crontab-answer" <<'EOF'
  > BONDI_CRONTAB_CONTENTS
  > # BEGIN BONDI CRON
  > 0 3 * * * docker exec bondi-orchestrator sh -c 'bondi-server run < /etc/bondi/cron/kept/run.json'
  > # END BONDI CRON
  > BONDI_CRONTAB_END
  > EOF
  $ : > "$SSH_ARGV_LOG"
  $ bondi-client setup < /dev/null > kept.log 2>&1
  $ KEPT_EXIT=$?
  $ echo "$UNREAD_EXIT $KEPT_EXIT"
  0 0
  $ grep -c -F -- 'nothing was removed' kept.log
  0
  [1]

Neither run's output carries a line of the crontab.

  $ grep -c -F -- 'bondi-server run <' unread.log kept.log
  unread.log:0
  kept.log:0
  [1]
