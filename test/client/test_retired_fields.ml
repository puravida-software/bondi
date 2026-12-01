open Alcotest
module Retired_fields = Bondi_client.Retired_fields

(* Every fixture is written as JSON rather than as a record, because the scan's
   subject is the untyped document: it runs before the strict decode and the
   keys it names are exactly the ones no record can hold any more. *)
let refusal ~expectation json =
  match Retired_fields.check (Yojson.Safe.from_string json) with
  | Ok () -> fail expectation
  | Error message -> message

let names ~what ~needle message =
  check bool
    (Printf.sprintf "the refusal names %s, got: %s" what message)
    true
    (Bondi_common.String_utils.contains ~needle message)

let says_nothing_about ~what ~needle message =
  check bool
    (Printf.sprintf "the refusal says nothing about %s, got: %s" what message)
    false
    (Bondi_common.String_utils.contains ~needle message)

let test_retired_bind_address_is_named () =
  let message =
    refusal ~expectation:"expected a declared bind_address to be refused"
      {|{"bondi_server": {"version": "0.1.0", "bind_address": "0.0.0.0"}}|}
  in
  names ~what:"the key" ~needle:"bondi_server.bind_address" message;
  (* The second assertion is what stops a message that lists every retired key
     regardless of what the document declares from passing the first. *)
  says_nothing_about ~what:"a key this document does not declare"
    ~needle:"api_token" message

(* The rotation advice is the only thing this feature carries forward from the
   deprecation warning it replaces: a credential that sat in a configuration
   file is compromised whether or not anything still reads it. The value itself
   is not echoed -- a terminal, a CI log and a scrollback are all poorer places
   for a secret than the file it came from. *)
let test_retired_api_token_says_rotate () =
  let message =
    refusal ~expectation:"expected a declared api_token to be refused"
      {|{"bondi_server": {"version": "0.1.0", "api_token": "not-a-real-token"}}|}
  in
  names ~what:"the key" ~needle:"bondi_server.api_token" message;
  names ~what:"what to do about the value" ~needle:"rotate" message;
  says_nothing_about ~what:"the token's value" ~needle:"not-a-real-token"
    message

(* A key counts as declared whatever it is set to, including written with no
   value at all: it is the member that stops the manifest parsing, not the
   value. A half-edited manifest -- a line emptied after reading the refusal
   rather than removed -- is exactly where that shape turns up. *)
let test_a_retired_key_with_no_value_is_named () =
  let message =
    refusal
      ~expectation:"expected a bind_address written with no value to be refused"
      {|{"bondi_server": {"version": "0.1.0", "bind_address": null}}|}
  in
  names ~what:"the key" ~needle:"bondi_server.bind_address" message

(* The second server carries the port, so the path in the message can only be
   right if the scan walked the list and counted it. A scan that reported the
   first entry, or the list itself, fails here. *)
let test_retired_server_port_is_named () =
  let message =
    refusal ~expectation:"expected a port under a server entry to be refused"
      {|{"service": {"name": "web", "port": 8080,
                     "servers": [{"ip_address": "10.0.0.1"},
                                 {"ip_address": "10.0.0.2", "port": 9}]}}|}
  in
  names ~what:"the server entry that declares it"
    ~needle:"service.servers[1].port" message

(* The operator edits the file once, so one message answers for every retired
   key the document declares -- including the one under a cron job's server,
   which is the same record as a service's and stops parsing for the same
   reason. *)
let test_every_retired_key_is_named_at_once () =
  let message =
    refusal
      ~expectation:
        "expected a document declaring four retired keys to be refused"
      {|{"bondi_server": {"version": "0.1.0",
                          "bind_address": "127.0.0.1",
                          "api_token": "not-a-real-token"},
         "service": {"name": "web", "port": 8080,
                     "servers": [{"ip_address": "10.0.0.1", "port": 9}]},
         "cron_jobs": [{"name": "nightly", "image": "acme/report",
                        "schedule": "0 3 * * *",
                        "server": {"ip_address": "10.0.0.2", "port": 9}}]}|}
  in
  names ~what:"the binding address" ~needle:"bondi_server.bind_address" message;
  names ~what:"the token" ~needle:"bondi_server.api_token" message;
  names ~what:"the service's server port" ~needle:"service.servers[0].port"
    message;
  names ~what:"the cron job's server port" ~needle:"cron_jobs[0].server.port"
    message

(* [service.port] is the port the operator's own container listens on and is
   read on every deploy. It is one word from the field being retired, which is
   the confusion this case exists to catch: a scan matching the bare word would
   refuse every manifest in the estate.

   Both arms run against the same fixture. Without the second, an [Ok ()] here
   is satisfied by a scan that finds nothing anywhere -- including one that
   never reaches inside [service] at all. *)
let test_service_port_is_not_retired () =
  let clean =
    {|{"bondi_server": {"version": "0.1.0"},
       "service": {"name": "web", "port": 8080,
                   "servers": [{"ip_address": "10.0.0.1"}]}}|}
  in
  (match Retired_fields.check (Yojson.Safe.from_string clean) with
  | Ok () -> ()
  | Error message ->
      fail (Printf.sprintf "expected service.port to be read, got: %s" message));
  let with_server_port =
    {|{"bondi_server": {"version": "0.1.0"},
       "service": {"name": "web", "port": 8080,
                   "servers": [{"ip_address": "10.0.0.1", "port": 9}]}}|}
  in
  let message =
    refusal
      ~expectation:
        "expected the same fixture to be refused once its server declares a \
         port"
      with_server_port
  in
  names ~what:"the server's port and not the service's"
    ~needle:"service.servers[0].port" message

(* [drain_grace_period] sits on the service itself, not on a server entry
   under it, so the path is the service's. The fixture also declares
   [service.port], which is read on every deploy: a scan that refused every key
   under [service] would name it too. *)
let test_service_drain_grace_period_retired () =
  let message =
    refusal ~expectation:"expected a declared drain_grace_period to be refused"
      {|{"service": {"name": "web", "port": 8080, "drain_grace_period": 5,
                     "servers": [{"ip_address": "10.0.0.1"}]}}|}
  in
  names ~what:"the key" ~needle:"service.drain_grace_period" message;
  names ~what:"what to do about it" ~needle:"Remove the line" message;
  says_nothing_about ~what:"the service's own port" ~needle:"service.port"
    message

(* Through the read itself, as a command reads [bondi.yaml]. Every retired key
   is declared at once, under each block that can hold one. The token's value
   is shaped like a credential and the environment holds another, and the
   whole message is compared, so a refusal that echoed either would not match.
*)
let test_read_refuses_every_retired_field () =
  let yaml =
    {|service:
  name: web
  image: acme/web
  port: 8080
  env_vars: {}
  drain_grace_period: 5
  servers:
    - ip_address: 10.0.0.1
      port: 22
bondi_server:
  version: 0.1.0
  bind_address: 0.0.0.0
  api_token: "s3cr&t<\"\\x"
cron_jobs:
  - name: nightly
    image: acme/job
    schedule: "0 3 * * *"
    server:
      ip_address: 10.0.0.2
      port: 22
|}
  in
  let expected =
    String.concat "\n"
      [
        "bondi.yaml declares settings Bondi no longer reads, and a manifest \
         that declares one does not parse at all. Remove them and run again.";
        "bondi_server.bind_address: it is no longer read. The orchestrator \
         serves nothing over the network, so there is no socket to bind. \
         Remove the line.";
        "bondi_server.api_token: it is no longer read. The orchestrator serves \
         nothing over the network, so there is no request to authenticate. \
         Remove the line, and rotate the value if it was ever a real secret -- \
         a credential that sat in a configuration file is compromised whether \
         or not anything still reads it.";
        "service.drain_grace_period: it is no longer read. A blue-green deploy \
         stops the old container while it is still attached to the network, \
         and waits for no drain. Remove the line.";
        "service.servers[0].port: it is no longer read. Nothing dials the \
         orchestrator's port any more, and this was never the SSH port. Remove \
         the line. This is not the port under service, which is the port your \
         own container listens on and is read on every deploy.";
        "cron_jobs[0].server.port: it is no longer read. Nothing dials the \
         orchestrator's port any more, and this was never the SSH port. Remove \
         the line. This is not the port under service, which is the port your \
         own container listens on and is read on every deploy.";
      ]
  in
  check (result unit string) "the read refuses, naming every retired key"
    (Error expected)
    (Result.map
       (fun _ -> ())
       (Bondi_client.Config_file.of_text
          ~env:[ ("SECRET", "s3cr&t<\"\\y") ]
          yaml))

let () =
  run "retired fields"
    [
      ( "the read",
        [
          test_case "the read refuses every retired field, naming each" `Quick
            test_read_refuses_every_retired_field;
        ] );
      ( "a retired key is refused by name",
        [
          test_case "a declared bind_address is named" `Quick
            test_retired_bind_address_is_named;
          test_case "a declared api_token says to rotate it" `Quick
            test_retired_api_token_says_rotate;
          test_case "a retired key written with no value is named" `Quick
            test_a_retired_key_with_no_value_is_named;
          test_case "a port under a server entry is named" `Quick
            test_retired_server_port_is_named;
          test_case "a declared service.drain_grace_period is named" `Quick
            test_service_drain_grace_period_retired;
          test_case "every retired key is named at once" `Quick
            test_every_retired_key_is_named_at_once;
          test_case "service.port is not retired" `Quick
            test_service_port_is_not_retired;
        ] );
    ]
