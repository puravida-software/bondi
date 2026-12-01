A manifest straight from `bondi init` asks for two variables, the registry
user and password. Run with neither set, every command that reads bondi.yaml
stops at the read with exit 1, names each variable with its field and line,
and contacts no host. It does not crash.

  $ ROOT="$PWD"

The stub records every SSH call, so the absence of one can be asserted, and
answers nothing.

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
  $ unset REGISTRY_USER REGISTRY_PASS

  $ rm -rf fresh && mkdir fresh && cd fresh
  $ bondi-client init
  Initialising Bondi!
  Bondi initialised successfully!

Deploy, with nothing exported. Stdout is set aside: the sentence is on stderr.

  $ : > "$SSH_ARGV_LOG"
  $ bondi-client deploy x:v1 > /dev/null
  Error reading configuration: bondi.yaml asks for environment variables that are not set. Set them and run again.
  REGISTRY_USER: service.registry_user, line 5, column 18
  REGISTRY_PASS: service.registry_pass, line 6, column 18
  [1]

Status, the same way.

  $ bondi-client status > /dev/null
  Error reading configuration: bondi.yaml asks for environment variables that are not set. Set them and run again.
  REGISTRY_USER: service.registry_user, line 5, column 18
  REGISTRY_PASS: service.registry_pass, line 6, column 18
  [1]

Neither asked anything of a host.

  $ wc -l < "$SSH_ARGV_LOG"
  0

With the password set and the user not, only the user is named. The password
holds characters a careless message would mangle or leak, and the message
above, less one line, is all that is printed.

  $ REGISTRY_PASS='s3cr&t<"\x' bondi-client deploy x:v1 > /dev/null
  Error reading configuration: bondi.yaml asks for environment variables that are not set. Set them and run again.
  REGISTRY_USER: service.registry_user, line 5, column 18
  [1]

With both set, the same manifest reads. The template also mentions variables
inside commented-out examples; those are not asked for. The run stops at the
target, which the template never declares, so the read ran to the end.

  $ REGISTRY_USER=someone REGISTRY_PASS='s3cr&t<"\x' \
  >   bondi-client deploy x:v1 > /dev/null
  Unknown deployment target: x
  [1]

Status, with both set, gets past the read and asks the box.

  $ : > "$SSH_ARGV_LOG"
  $ REGISTRY_USER=someone REGISTRY_PASS='s3cr&t<"\x' \
  >   bondi-client status > /dev/null 2>&1
  $ test -s "$SSH_ARGV_LOG" && echo asked
  asked
