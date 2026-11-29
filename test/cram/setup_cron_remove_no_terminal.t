A cron job `bondi.yaml` no longer declares is removed only when a person at a
terminal says yes. With no terminal there is nobody to ask, so setup removes
nothing, names the job it would have removed, and carries on exactly as it would
have on a box that never held the job. A real box is not reached from here:
setup runs over SSH, and the stub below stands in for the host.

The fixtures are removed first so the file is re-runnable in a directory a
previous run has already written to.

  $ ROOT="$PWD"
  $ rm -rf box ssh-argv.log stale.log kept.log

The box's crontab section is a file the stub prints, so the two runs below
differ by that file alone. The payload directory holds both jobs' files.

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

`kept` is declared and `old` is not.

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

The section holds `old` beside `kept`, and standard input is not a terminal.

  $ cat > "$BOX/crontab" <<'EOF'
  > # BEGIN BONDI CRON
  > 0 4 * * * docker exec bondi-orchestrator sh -c 'bondi-server run < /etc/bondi/cron/old/run.json'
  > 0 3 * * * docker exec bondi-orchestrator sh -c 'bondi-server run < /etc/bondi/cron/kept/run.json'
  > # END BONDI CRON
  > EOF
  $ : > "$SSH_ARGV_LOG"
  $ bondi-client setup < /dev/null > stale.log 2>&1
  $ STALE_EXIT=$?

The run reached the removal: the list names `old` and the files that would go
with it, and the line after it says nothing was removed and names `old` again.
No line of the crontab reached the output.

  $ grep -F -- 'no longer declares' stale.log
  server 127.0.0.1 fires cron jobs bondi.yaml no longer declares for it; removing one takes its crontab line off the box, then its files:
  $ grep -F -- '  old' stale.log
    old, with its run and secrets files
  $ grep -F -- 'no terminal' stale.log
  no terminal to ask at, so nothing was removed from server 127.0.0.1; run at a terminal, setup would remove cron job old
  $ grep -c -F -- 'bondi-server run <' stale.log
  0
  [1]

Nobody was asked, so the question was never printed, and no removal was sent.

  $ grep -c -F -- 'remove them?' stale.log
  0
  [1]
  $ grep -c -F -- 'unschedule' ssh-argv.log
  0
  [1]

The closing line is the run's, and no cron job is in it.

  $ grep -F -- 'setup changed' stale.log
  setup changed on server 127.0.0.1: orchestrator 0.33.0 created
  $ grep -F -- 'setup changed' stale.log | grep -c -F -- 'cron job'
  0
  [1]

The same box with `old` gone from the section: the run this feature must not
have changed. It exits as the run above did.

  $ cat > "$BOX/crontab" <<'EOF'
  > # BEGIN BONDI CRON
  > 0 3 * * * docker exec bondi-orchestrator sh -c 'bondi-server run < /etc/bondi/cron/kept/run.json'
  > # END BONDI CRON
  > EOF
  $ : > "$SSH_ARGV_LOG"
  $ bondi-client setup < /dev/null > kept.log 2>&1
  $ KEPT_EXIT=$?
  $ echo "$STALE_EXIT $KEPT_EXIT"
  0 0
  $ grep -c -F -- 'no longer declares' kept.log
  0
  [1]
  $ grep -F -- 'setup changed' kept.log
  setup changed on server 127.0.0.1: orchestrator 0.33.0 created
