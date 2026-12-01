Setup with no config file.

  $ bondi-client setup 2>&1
  Error reading configuration: Sys_error("bondi.yaml: No such file or directory")
  [1]

Setup with invalid YAML.

  $ echo "bad: yaml: [" > bondi.yaml
  $ bondi-client setup 2>&1
  Error reading configuration: bondi.yaml is not valid YAML: mapping values are not allowed in this context. Reading stopped at line 1, column 10.
  [1]

Setup with valid config but no servers.

  $ cat > bondi.yaml <<'EOF'
  > bondi_server:
  >   version: "0.1.0"
  > EOF
  $ bondi-client setup 2>&1
  Error: no servers configured. Add servers to bondi.yaml or configure a service with servers.
  [1]

A configuration declaring two fields Bondi no longer reads is refused when it
is read, naming both, before this run reaches anything the configuration is
about. The token's value is not printed.

  $ cat > bondi.yaml <<'EOF'
  > bondi_server:
  >   version: "0.1.0"
  >   bind_address: "0.0.0.0"
  >   api_token: "not-a-real-token"
  > EOF
  $ bondi-client setup 2>&1
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  bondi_server.bind_address: it is no longer read. The orchestrator serves nothing over the network, so there is no socket to bind. Remove the line.
  bondi_server.api_token: it is no longer read. The orchestrator serves nothing over the network, so there is no request to authenticate. Remove the line, and rotate the value if it was ever a real secret -- a credential that sat in a configuration file is compromised whether or not anything still reads it.
  [1]

The refusal is written to stderr, as deploy writes the same sentences. Stdout
carries none of it.

  $ bondi-client setup 2>/dev/null
  [1]
  $ bondi-client setup >/dev/null
  Error reading configuration: bondi.yaml declares settings Bondi no longer reads, and a manifest that declares one does not parse at all. Remove them and run again.
  bondi_server.bind_address: it is no longer read. The orchestrator serves nothing over the network, so there is no socket to bind. Remove the line.
  bondi_server.api_token: it is no longer read. The orchestrator serves nothing over the network, so there is no request to authenticate. Remove the line, and rotate the value if it was ever a real secret -- a credential that sat in a configuration file is compromised whether or not anything still reads it.
  [1]
