A value filled into bondi.yaml from the environment is sent to the box exactly
as it was set: no HTML escaping, no YAML escape read into it, no newline folded
into a space. `{{V}}` and `{{{V}}}` mean the same and send the same payload.

What is stubbed here is the box: the stub answers the orchestrator listing and
the deploy, and keeps the deploy's stdin, the payload, in a file. The fixtures
are removed first so the file is re-runnable in a directory a previous run has
already written to.

A host without python3 fails here with the message below, instead of a bare
"not found" further down; the decoder at the end needs it.

  $ command -v python3 > /dev/null || echo "this test needs python3 on PATH (see CONTRIBUTING.md)"

  $ ROOT="$PWD"
  $ rm -f payload.json payload-triple.json expected.bin decoded.bin
  $ mkdir -p "$ROOT/bin"
  $ cat > "$ROOT/bin/ssh" <<'STUB'
  > #!/bin/sh
  > while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
  > shift
  > case "$1" in
  >   'docker ps -a --filter name=^/bondi-orchestrator$'*)
  >     echo 'mlopez1506/bondi-server:0.32.0' ;;
  >   'docker exec -i bondi-orchestrator bondi-server deploy')
  >     cat > "$DEPLOY_PAYLOAD_LOG"
  >     echo 'deployed' ;;
  >   *) cat > /dev/null ;;
  > esac
  > STUB
  $ chmod +x "$ROOT/bin/ssh"
  $ export PATH="$ROOT/bin:$PATH"

The value: an ampersand, a double quote, a backslash, a newline and a two-byte
UTF-8 character, written to a file byte for byte so it can be compared with
what arrives.

  $ printf '&"\\\n\303\251' > expected.bin
  $ od -An -c expected.bin
     &   "   \  \n 303 251
  $ export V="$(cat expected.bin)"

  $ cat > bondi.yaml <<'EOF'
  > service:
  >   name: web
  >   image: acme/web
  >   env_vars:
  >     V: "{{V}}"
  >   servers:
  >     - ip_address: 127.0.0.1
  >       ssh:
  >         user: deploy
  > bondi_server:
  >   version: "0.32.0"
  > EOF

  $ DEPLOY_PAYLOAD_LOG="$ROOT/payload.json" bondi-client deploy web:v1 2>/dev/null
  Deployment process initiated...
  Deploying to server: 127.0.0.1
  Deployment initiated on server 127.0.0.1

The payload, decoded by a JSON reader that is not Bondi's, carries the value
as exactly the bytes that were set.

  $ python3 -I -c 'import json, sys; sys.stdout.buffer.write(json.load(open(sys.argv[1], encoding="utf-8"))["env_vars"]["V"].encode("utf-8"))' payload.json > decoded.bin
  $ od -An -c decoded.bin
     &   "   \  \n 303 251
  $ cmp expected.bin decoded.bin && echo identical
  identical

The same manifest with the triple-brace form sends the same payload, byte for
byte.

  $ sed -i 's/"{{V}}"/"{{{V}}}"/' bondi.yaml
  $ grep '    V:' bondi.yaml
      V: "{{{V}}}"
  $ DEPLOY_PAYLOAD_LOG="$ROOT/payload-triple.json" bondi-client deploy web:v1 2>/dev/null
  Deployment process initiated...
  Deploying to server: 127.0.0.1
  Deployment initiated on server 127.0.0.1
  $ cmp payload.json payload-triple.json && echo identical
  identical
