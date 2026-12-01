A bondi.yaml that is not YAML is refused when it is read: exit 1, one sentence
saying where reading stopped, and no host contacted. It does not crash. When
the line it stopped on holds a placeholder, the sentence says how to write one.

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

An unclosed flow sequence. Stdout is set aside: the sentence is on stderr.

  $ cd "$ROOT" && rm -rf unclosed && mkdir unclosed && cd unclosed
  $ cat > bondi.yaml <<'EOF'
  > service:
  >   name: web
  >   image: acme/web
  >   a: [
  > EOF
  $ bondi-client deploy web:v1 > /dev/null
  Error reading configuration: bondi.yaml is not valid YAML: did not find expected node content. Reading stopped at line 4, column 7.
  [1]
  $ bondi-client status > /dev/null
  Error reading configuration: bondi.yaml is not valid YAML: did not find expected node content. Reading stopped at line 4, column 7.
  [1]

A placeholder followed by more text, outside quotes. The variable is set, to a
value a careless message would leak, and the sentence is all that is printed.

  $ cd "$ROOT" && rm -rf trailing && mkdir trailing && cd trailing
  $ cat > bondi.yaml <<'EOF'
  > service:
  >   name: web
  >   image: acme/web
  >   registry_user: {{X}} tail
  >   env_vars: {}
  >   servers:
  >     - ip_address: 127.0.0.1
  >       ssh:
  >         user: deploy
  > bondi_server:
  >   version: "0.32.0"
  > EOF
  $ X='s3cr&t<"\x' bondi-client deploy web:v1 > /dev/null
  Error reading configuration: bondi.yaml is not valid YAML: did not find expected key. Reading stopped at line 4, column 23. That line holds "{{": a placeholder goes inside a quoted value, as in "{{NAME}}".
  [1]

Neither file asked anything of a host.

  $ wc -l < "$SSH_ARGV_LOG"
  0

The same line in quotes reads. The run stops at the target, which this
manifest does not declare, so the read ran to the end.

  $ sed -i 's/{{X}} tail/"{{X}} tail"/' bondi.yaml
  $ grep registry_user bondi.yaml
    registry_user: "{{X}} tail"
  $ X='s3cr&t<"\x' bondi-client deploy other:v1 > /dev/null
  Unknown deployment target: other
  [1]

Deploying the service it does declare reaches the box, so the empty log above
is the refusal's doing and not a stub that is never called. Only the log is
read: the stub answers nothing, so the run fails on the box.

  $ X='s3cr&t<"\x' bondi-client deploy web:v1 > /dev/null 2>&1
  [1]
  $ test -s "$SSH_ARGV_LOG" && echo asked
  asked
