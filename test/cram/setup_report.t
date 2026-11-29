`bondi setup` reported what its plan executed and never what the box ends up in.
The state that matters — what is actually running once the run is over — was left
to a manual check. Setup now ends on the same report `bondi status` prints, built
by the same code from the same two sources, and it reaches it on every exit path.

  $ ROOT="$PWD"

The stub answers the plan's commands and, separately, the reads the report takes
off the host: the container listing, the inspection that carries health, the
crontab spool file, and the bounded wait `setup` runs against each container the
inspection says has a healthcheck to answer for. This host's checks pass.

  $ mkdir -p "$ROOT/bin"
  $ cat > "$ROOT/bin/ssh" <<'STUB'
  > #!/bin/sh
  > while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
  > shift
  > printf '%s\n' "$1" >> "$SSH_ARGV_LOG"
  > cat > /dev/null
  > case "$1" in
  >   # The pull setup takes ahead of any stop or run, answered as the docker
  >   # CLI answers one for an image already on the box: four lines on stdout,
  >   # exit 0.
  >   'docker pull '*)
  >     ref=$(printf '%s\n' "$1" | sed "s/^docker pull '\(.*\)'\$/\1/")
  >     printf '%s: Pulling from %s\n' "${ref##*:}" "${ref%:*}"
  >     printf 'Digest: sha256:66a6306db78bf2dbf3487f293aa8d6990d8e506fdffab9cc43fe422becf886e4\n'
  >     printf 'Status: Image is up to date for %s\n%s\n' "$ref" "$ref" ;;
  >   *BONDI_NETWORK_PRESENT*) echo BONDI_NETWORK_PRESENT ;;
  >   *BONDI_ACME_PRESENT*) echo 'BONDI_ACME_PRESENT root:root 600' ;;
  >   'docker --version') echo 'Docker version 27.0.0, build deadbeef' ;;
  >   *BONDI_CRON_DOCKER_PRESENT*) echo 'BONDI_CRON_DOCKER_PRESENT /usr/bin/docker' ;;
  >   'curl --version') echo 'curl 8.5.0 (x86_64-pc-linux-gnu) libcurl/8.5.0' ;;
  >   # The three readings setup takes off the box once it has started the
  >   # container: the wait for a running state, the server's own check inside
  >   # it, and a read of the container's log stream for the line the check
  >   # writes to its diagnostic sink. The check writes a document and the log
  >   # read carries the marker because an answer that says nothing is a
  >   # rejection rather than a pass, so a command falling through to the
  >   # catch-all below would fail this run for a reason no fixture here chose.
  >   'attempt=0; while'*) : ;;
  >   *'bondi-server check'*) echo '{"ready":true,"probes":[]}' ;;
  >   'docker logs --tail'*) echo 'bondi check: diagnostic sink is writable' ;;
  >   *"'--name' 'bondi-gateway'"*) echo 'a1b2c3d4e5f6' ;;
  >   *BONDI_CONTAINER_TIMEOUT*) echo BONDI_CONTAINER_HEALTHY ;;
  >   'docker ps -a --format'*)
  >     printf 'my-service\tacme/app:1.4.0\trunning\n'
  >     printf 'bondi-orchestrator\tmlopez1506/bondi-server:0.10.3\trunning\n'
  >     printf 'bondi-gateway\texample.com/ib-gateway:10.48.1e\trunning\n'
  >     printf 'legacy-worker\told/worker:1.2\trunning\n' ;;
  >   'docker ps -aq | while read -r id'*)
  >     printf '/my-service\tdeclared\thealthy\t0\t2026-08-01T10:00:00.111111111Z\n'
  >     printf '/bondi-orchestrator\tundeclared\t\t0\t2026-08-01T09:00:00.222222222Z\n'
  >     printf '/bondi-gateway\tdeclared\t\t0\t2026-08-01T09:30:00.444444444Z\n'
  >     printf '/legacy-worker\tundeclared\t\t3\t2026-07-30T22:15:00.333333333Z\n' ;;
  >   *'/var/spool/cron/crontabs/root'*)
  >     echo BONDI_CRONTAB_CONTENTS
  >     echo '# BEGIN BONDI CRON'
  >     echo "0 6 * * * curl -s -X POST -d '{\"job\":\"daily-close\",\"secret\":\"s3cr3t\"}' http://127.0.0.1:3030/api/v1/run"
  >     echo '# END BONDI CRON'
  >     echo BONDI_CRONTAB_END ;;
  >   # The host's applied restart policy. Without this arm the command falls
  >   # through to *) and answers nothing, which setup reads as a refusal to
  >   # report rather than as agreement.
  >   *'RestartPolicy'*) echo unless-stopped ;;
  >   # The payload directory the crontab section is compared against. Without
  >   # this arm the command falls through to *) and answers nothing, which is a
  >   # listing that never happened rather than a directory that is empty -- and
  >   # the report says so, correctly, in a fixture that is about something else.
  >   *BONDI_CRON_PAYLOAD_LISTED*)
  >     echo BONDI_CRON_PAYLOAD_LISTED
  >     echo BONDI_CRON_PAYLOAD_END ;;
  >   # The orchestrator's image on its own, which is the version the report's
  >   # orchestrator read holds this box to before running a subcommand inside
  >   # its container. Without this arm the command falls through to *) and
  >   # answers nothing, which reads as a box whose version could not be read --
  >   # the same unavailable source for a reason no fixture chose. The pattern
  >   # ends the command rather than merely containing it: the probe's own
  >   # listing asks for {{.State}} and {{.Image}} together, and an arm that
  >   # matched both would answer the probe with a version.
  >   *'name=^/bondi-orchestrator$'*"--format '{{.Image}}'") echo 'mlopez1506/bondi-server:0.10.3' ;;
  >   # This box is below the floor, so its orchestrator is never asked. The arm
  >   # is here so that a change which stopped asking the version would show up
  >   # as this line rather than as a silent fall-through to *).
  >   *'bondi-server status'*) echo 'a box below the floor was asked anyway' >&2; exit 1 ;;
  >   *) : ;;
  > esac
  > STUB
  $ chmod +x "$ROOT/bin/ssh"
  $ export PATH="$ROOT/bin:$PATH"

Port 9 is the discard port and nothing listens on it, so the orchestrator's HTTP
source is refused immediately rather than waited out. Its message is the
operating system's own and is normalised below: what these cases assert is that
the source's row is produced, not how the kernel words a refusal.

  $ export SSH_ARGV_LOG="$PWD/ssh-argv.log"
  $ : > "$SSH_ARGV_LOG"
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
  >   version: "0.15.0"
  > cron_jobs:
  >   - name: daily-close
  >     image: example.com/daily-close
  >     schedule: "0 6 * * *"
  >     server:
  >       ip_address: 127.0.0.1
  >       port: 9
  >       ssh:
  >         user: deploy
  >         private_key_contents: "not-a-real-key"
  >         private_key_pass: ""
  > managed_containers:
  >   - name: gateway
  >     image: example.com/ib-gateway
  >     tag: "10.48.1e"
  >     restart: unless-stopped
  > EOF

A run that converged every phase ends on the table, with a row for each declared
component and one for the container the host holds that nothing declares. The
lines the run printed on its way there are unchanged: the section's only entry
is a line an older bondi wrote for a job bondi.yaml still declares, which the
reader names, so there is nothing to remove and nothing to say about it.

  $ bondi-client setup > out.log 2>&1
  $ sed 's/not reachable: .*/not reachable: <detail>/' out.log
  Setting up the servers...
  Processing server: 127.0.0.1
  Docker is already installed on server 127.0.0.1: Docker version 27.0.0, build deadbeef
  Network bondi-network is present on server 127.0.0.1
  cron on server 127.0.0.1 resolves docker at /usr/bin/docker
  curl on server 127.0.0.1 can run the crontab lines an older bondi wrote: curl 8.5.0 (x86_64-pc-linux-gnu) libcurl/8.5.0
  ACME file is already root:root 600 on server 127.0.0.1: /etc/traefik/acme/acme.json
  Pulled mlopez1506/bondi-server:0.15.0 on server 127.0.0.1
  bondi-orchestrator is ready on server 127.0.0.1: mlopez1506/bondi-server:0.15.0
  No alloy is configured for server 127.0.0.1: /etc/bondi/alloy is not on the host
  Wrote secret environment file on server 127.0.0.1: /etc/bondi/gateway/env
  bondi-gateway container started on server 127.0.0.1: a1b2c3d4e5f6
  setup changed on server 127.0.0.1: orchestrator 0.15.0 created, gateway created
  
  Server: 127.0.0.1
  
  Service
    NAME                   SOURCE  IMAGE                            TAG          STATUS        RESTARTS  HEALTH
    my-service             docker  acme/app                         1.4.0        running       0         healthy
                           orch    not reachable: <detail>
  
  Cron Jobs
    NAME                   SOURCE  IMAGE                            TAG          STATUS        RESTARTS  HEALTH
    daily-close            docker  -                                -            not found     -         -
                           orch    not reachable: <detail>
  
  Infrastructure
    NAME                   SOURCE  IMAGE                            TAG          STATUS        RESTARTS  HEALTH
    bondi-orchestrator     docker  mlopez1506/bondi-server          0.10.3       running       0         no healthcheck defined
                           orch    not reachable: <detail>
    bondi-traefik          docker  -                                -            not found     -         -
                           orch    not reachable: <detail>
    bondi-gateway          docker  example.com/ib-gateway           10.48.1e     running       0         healthy
                           orch    not reachable: <detail>
    legacy-worker          docker  old/worker                       1.2          running       3         no healthcheck defined  [undeclared]
                           orch    not reachable: <detail>
  
  Crontab
    bondi section          docker  1 jobs (entry 1 could not be read)


A converged run still exits zero. The report is additive: it does not change what
a run that succeeded reports about itself.

  $ : > ssh-argv.log
  $ bondi-client setup > /dev/null 2>&1
  $ echo $?
  0

A run ends its account with one line naming what it changed, here the two
containers it created and nothing it read back. An account that was never taken
and one with nothing in it would otherwise read alike. It is said exactly once for
the one server, and it changes no exit code -- both asserted on the same run,
because a line printed by a command that then failed would be a different fact
from this one.

  $ : > ssh-argv.log
  $ bondi-client setup > out.log 2>&1
  $ echo $?
  0
  $ grep -F -- 'setup changed' out.log
  setup changed on server 127.0.0.1: orchestrator 0.15.0 created, gateway created

That this run's account was taken, rather than never printed, is pinned by the
whole of its output above, where the closing line stands between the last line
the plan printed and the table. It lists what the run created and nothing it
read back, and the affirmative arm for a run that does correct something is in
setup_orchestrator.t, on the same code and a host that reports a different
policy.

The report is taken after the plan has run, so it is the final state it describes
rather than the one the plan started from. The three reads are independent and
the order among themselves is not fixed; what is fixed is that they follow the
last thing the plan did.

  $ RAN=$(grep -n -F -- "'--name' 'bondi-gateway'" ssh-argv.log | tail -1 | cut -d: -f1)
  $ READ=$(grep -n -F -- 'docker ps -a --format' ssh-argv.log | head -1 | cut -d: -f1)
  $ test "$READ" -gt "$RAN" && echo "the host is read after it is converged"
  the host is read after it is converged

The orchestrator was genuinely looked for — once for the server, with its one
answer then carried onto every row. The stub answers every read from the same
fixture whether or not this run converged anything, so what the report sees is
the box as it stood before: a server from before there were subcommands to ask
it with. The answer is therefore the refusal, naming what the box reported,
what is required and the command that fixes it. What the normalisation above
hides is that wording, not whether the source was consulted. A run that quietly
declined to look would print a different sentence here, and every row carries
the source's own account of why it has nothing.

  $ grep -c "not reachable: the server is running bondi-server 0.10.3, but this command runs a 'bondi-server' subcommand" out.log
  6

Nothing the report printed carries a line of the crontab, or any part of one. The
fixture's payload holds a secret precisely so this assertion has something to
catch. The line is one nothing writes any more and the reader no longer
understands, so the table above counts it and gives its position instead of a
name -- and that count is what proves the section was read at all rather than
silently skipped.

  $ grep -c 's3cr3t' out.log
  0
  [1]
