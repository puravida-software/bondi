A placeholder written without quotes is not a string to YAML: `{{X}}` reads
as a mapping, so nothing can be filled into it. bondi.yaml is refused when it
is read, even with the variable set: exit 1, the field and its line, and the
quoted form to write instead. No host is contacted, and the variable's value is
never printed.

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

The variable is set, to a value a careless message would mangle or leak.

  $ export X='s3cr&t<"\x'

  $ rm -rf unquoted && mkdir unquoted && cd unquoted
  $ cat > bondi.yaml <<'EOF'
  > service:
  >   name: web
  >   image: acme/web
  >   registry_user: {{X}}
  >   env_vars: {}
  >   servers:
  >     - ip_address: 127.0.0.1
  >       ssh:
  >         user: deploy
  > bondi_server:
  >   version: "0.32.0"
  > EOF

Stdout is set aside: the sentence is on stderr.

  $ bondi-client deploy web:v1 > /dev/null
  Error reading configuration: service.registry_user, line 4, column 18: the placeholder for X is not in quotes, so YAML does not read it as text. Write it in quotes, as "{{X}}".
  [1]
  $ bondi-client status > /dev/null
  Error reading configuration: service.registry_user, line 4, column 18: the placeholder for X is not in quotes, so YAML does not read it as text. Write it in quotes, as "{{X}}".
  [1]

No host was asked anything.

  $ wc -l < "$SSH_ARGV_LOG"
  0

Written as the message says, the same manifest reads. The run stops at the
target, which this manifest does not declare, so the read ran to the end.

  $ sed -i 's/{{X}}/"{{X}}"/' bondi.yaml
  $ grep registry_user bondi.yaml
    registry_user: "{{X}}"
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
