Deploy with valid args but no config file.

  $ bondi-client deploy app:v1 2>&1
  Deployment process initiated...
  Error reading configuration: Sys_error("bondi.yaml: No such file or directory")
  [1]

Deploy with invalid YAML.

  $ echo "not: valid: yaml: [" > bondi.yaml
  $ bondi-client deploy app:v1 2>&1
  Deployment process initiated...
  Error reading configuration: bondi.yaml is not valid YAML: mapping values are not allowed in this context. Reading stopped at line 1, column 11.
  [1]

Deploy with unknown target.

  $ cat > bondi.yaml <<'EOF'
  > bondi_server:
  >   version: "0.1.0"
  > EOF
  $ bondi-client deploy unknown:v1 2>&1
  Deployment process initiated...
  Unknown deployment target: unknown
  [1]

Deploy with valid target but no servers.

  $ cat > bondi.yaml <<'EOF'
  > service:
  >   name: web
  >   image: myimg
  >   port: 8080
  >   registry_user: null
  >   registry_pass: null
  >   env_vars: {}
  >   servers: []
  > traefik:
  >   domain_name: web.example.com
  >   image: traefik:v3.6.8
  >   acme_email: ops@example.com
  > bondi_server:
  >   version: "0.1.0"
  > EOF
  $ bondi-client deploy web:v1 2>&1
  Deployment process initiated...
  Error: no servers configured. Add servers to bondi.yaml under service or each cron job.
  [1]

The same configuration with two fields Bondi no longer reads is refused when
the file is read, naming both, before this run reaches anything the file is
about. The token's value is not printed.

  $ cat > bondi.yaml <<'EOF'
  > service:
  >   name: web
  >   image: myimg
  >   port: 8080
  >   registry_user: null
  >   registry_pass: null
  >   env_vars: {}
  >   servers: []
  > traefik:
  >   domain_name: web.example.com
  >   image: traefik:v3.6.8
  >   acme_email: ops@example.com
  > bondi_server:
  >   version: "0.1.0"
  >   bind_address: "0.0.0.0"
  >   api_token: "not-a-real-token"
  > EOF
  $ bondi-client deploy web:v1 2>&1
  Deployment process initiated...
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  bondi_server.bind_address: it is no longer read. The orchestrator serves nothing over the network, so there is no socket to bind. Remove the line.
  bondi_server.api_token: it is no longer read. The orchestrator serves nothing over the network, so there is no request to authenticate. Remove the line, and rotate the value if it was ever a real secret -- a credential that sat in a configuration file is compromised whether or not anything still reads it.
  [1]

The refusal is written to stderr. Stdout carries none of it, so whatever
reads a deploy's stdout reads only what the deploy did.

  $ bondi-client deploy web:v1 2>/dev/null
  Deployment process initiated...
  [1]
  $ bondi-client deploy web:v1 >/dev/null
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  bondi_server.bind_address: it is no longer read. The orchestrator serves nothing over the network, so there is no socket to bind. Remove the line.
  bondi_server.api_token: it is no longer read. The orchestrator serves nothing over the network, so there is no request to authenticate. Remove the line, and rotate the value if it was ever a real secret -- a credential that sat in a configuration file is compromised whether or not anything still reads it.
  [1]

A cron-declaring deploy reads the box's two cron sources and compares them
before it posts anything, so what it prints is the state it found rather than
the state it just created. The stub answers the version gate, the crontab spool,
the payload listing and the deploy itself, dispatching on the remote command
string the client sends. Every one of the four is an arm of its own: a command
that fell through to the catch-all would come back empty and succeed, and a
deploy that succeeded because nothing answered it is the one outcome these runs
must not be able to report. $CRON_FILES_KEPT is the only thing that differs
between the two runs below: it makes the payload directory hold the job's two
files. $ORCHESTRATOR_TAG is what the box reports its orchestrator to be, and the
version the pin expects unless a run says otherwise.

  $ ROOT="$PWD"
  $ mkdir -p "$ROOT/bin"
  $ cat > "$ROOT/bin/ssh" <<'STUB'
  > #!/bin/sh
  > while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
  > shift
  > case "$1" in
  >   'docker ps -a --filter name=^/bondi-orchestrator$'*)
  >     echo "mlopez1506/bondi-server:${ORCHESTRATOR_TAG:-0.20.0}" ;;
  >   *'/var/spool/cron/crontabs/root'*)
  >     echo BONDI_CRONTAB_CONTENTS
  >     echo '# BEGIN BONDI CRON'
  >     echo "0 3 * * * docker exec bondi-orchestrator sh -c 'bondi-server run < /etc/bondi/cron/nightly-report/run.json'"
  >     echo '# END BONDI CRON'
  >     echo BONDI_CRONTAB_END ;;
  >   *BONDI_CRON_PAYLOAD_LISTED*)
  >     echo BONDI_CRON_PAYLOAD_LISTED
  >     if [ -n "$CRON_FILES_KEPT" ]; then
  >       echo /etc/bondi/cron/nightly-report/run.json
  >       echo /etc/bondi/cron/nightly-report/env
  >     fi
  >     echo BONDI_CRON_PAYLOAD_END ;;
  >   'docker exec -i bondi-orchestrator bondi-server deploy')
  >     echo 'Error: No such container: bondi-orchestrator' >&2
  >     exit 1 ;;
  >   *) : ;;
  > esac
  > STUB
  $ chmod +x "$ROOT/bin/ssh"
  $ export PATH="$ROOT/bin:$PATH"

  $ cat > bondi.yaml <<'EOF'
  > cron_jobs:
  >   - name: nightly-report
  >     image: acme/report
  >     schedule: "0 3 * * *"
  >     server:
  >       ip_address: 127.0.0.1
  >       ssh:
  >         user: deploy
  >         private_key_contents: "not-a-real-key"
  >         private_key_pass: ""
  > bondi_server:
  >   version: "0.20.0"
  > EOF

The section still fires nightly-report and the directory holds neither of its
files, so the job fails at its next fire and this deploy is the thing that
repairs it. The divergence is named on its own line, in the ordinary output,
with no flag asked for it -- and the run carries straight on to contact the box,
which is what the line beneath it says. Nothing of the crontab line itself is
rendered: what is printed is a job's name and what the box will do with it.

  $ bondi-client deploy nightly-report:v1 > out.log 2>&1
  [1]
  $ head -3 out.log
  Deployment process initiated...
  cron job nightly-report on server 127.0.0.1 has neither its run file nor its secret environment file on the box, so it fails at its next fire until it is deployed again
  Deploying to server: 127.0.0.1

The same fixture with the files on the box. The two sources agree, so nothing
new is said -- silence here is the report, which is what makes the loud case
above legible -- and the exit code is the same as the run that diverged. No cram
deploy reaches an orchestrator, so both runs end on a box with no container to
run the command in rather than on a success; the claim these two arms pin is
that the divergence is not what decides the code, and it is pinned by the two
codes being equal rather than by either one's value. A divergence that refused,
or that set its own code, changes exactly one of these two blocks.

  $ CRON_FILES_KEPT=1 bondi-client deploy nightly-report:v1 > agreed.log 2>&1
  [1]
  $ head -2 agreed.log
  Deployment process initiated...
  Deploying to server: 127.0.0.1

The same box, a version behind what a crontab line needs. The gate refuses and
the run stops before anything is posted -- and no divergence is printed. The
two sources are read after the gate on purpose: a run that is about to refuse
should neither pay for two reads per server nor bury its own refusal under
them. $ORCHESTRATOR_TAG is the only thing that differs from the first run
above, whose payload directory is equally empty, so the silence below is where
the read sits and not a box whose two sources agree. Move that read above the
gate and the second arm stops being 0.

  $ ORCHESTRATOR_TAG=0.12.0 bondi-client deploy nightly-report:v1 > refused.log 2>&1
  [1]
  $ grep -c 'the server is running bondi-server 0.12.0' refused.log
  1
  $ grep -c 'cron job nightly-report on server' refused.log
  0
  [1]

A volume whose host path is relative refuses the file when it is read, so the
run stops before any server is contacted. The ssh put first on PATH here only
writes down each call it gets. The two runs below differ in the host path
alone: the absolute one reaches ssh, which is what makes the empty log of the
relative one mean the run never got that far.

  $ mkdir -p "$ROOT/logging-bin"
  $ cat > "$ROOT/logging-bin/ssh" <<'STUB'
  > #!/bin/sh
  > echo "$@" >> "$SSH_ARGV_LOG"
  > STUB
  $ chmod +x "$ROOT/logging-bin/ssh"
  $ volume_config() {
  >   cat > bondi.yaml <<EOF
  > service:
  >   name: web
  >   image: myimg
  >   port: 8080
  >   env_vars: {}
  >   volumes:
  >     - host: $1
  >       container: /data/invoices
  >       read_only: false
  >   servers:
  >     - ip_address: 127.0.0.1
  >       ssh:
  >         user: deploy
  >         private_key_contents: "not-a-real-key"
  >         private_key_pass: ""
  > traefik:
  >   domain_name: web.example.com
  >   image: traefik:v3.6.8
  >   acme_email: ops@example.com
  > bondi_server:
  >   version: "0.20.0"
  > EOF
  > }

  $ volume_config srv/myapp/invoices
  $ rm -f "$ROOT/relative.argv" && touch "$ROOT/relative.argv"
  $ SSH_ARGV_LOG="$ROOT/relative.argv" PATH="$ROOT/logging-bin:$PATH" bondi-client deploy web:v1 2>&1
  Deployment process initiated...
  Error reading configuration: invalid bondi.yaml: volume host path "srv/myapp/invoices" is not absolute: it must start with /
  [1]
  $ wc -l < "$ROOT/relative.argv"
  0

  $ volume_config /srv/myapp/invoices
  $ rm -f "$ROOT/absolute.argv" && touch "$ROOT/absolute.argv"
  $ SSH_ARGV_LOG="$ROOT/absolute.argv" PATH="$ROOT/logging-bin:$PATH" bondi-client deploy web:v1 > absolute.log 2>&1 || :
  $ test -s "$ROOT/absolute.argv" && echo ssh was called
  ssh was called
