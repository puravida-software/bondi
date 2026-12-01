open Alcotest
module Manifest_yaml = Bondi_client.Manifest_yaml
module Manifest_template = Bondi_client.Manifest_template
module Template_error = Bondi_client.Template_error
module Config_file = Bondi_client.Config_file

(* A value shaped like a credential, holding the characters most likely to be
   escaped, quoted or cut on the way into a message. Every manifest below asks
   for it, and the lookup answers it, so a message that echoed a value would
   hold it. *)
let secret = "s3cr&t<\"\\x"
let lookup name = if String.equal name "SECRET" then Some secret else None

let refusal text =
  match Manifest_yaml.parse text with
  | Error error -> Template_error.Yaml_parse error
  | Ok node -> (
      match Manifest_template.fill ~lookup node with
      | Ok _ -> fail (Printf.sprintf "expected %S to be refused" text)
      | Error error -> error)

let check_message name ~expected text =
  check string name expected (Template_error.message (refusal text))

(* One sentence per constructor, each compared whole: an exact match is what
   shows that nothing else -- a value, the text around a placeholder, a byte the
   YAML library quoted -- is in the line. Every error is produced by the read
   itself, from a manifest that also holds the secret. *)
let test_message_per_variant () =
  let asks_for_the_secret = "service:\n  registry_pass: \"{{SECRET}}\"\n" in
  check_message "an unquoted placeholder gives the quoted form"
    ~expected:
      "service.registry_user, line 3, column 18: the placeholder for X is not \
       in quotes, so YAML does not read it as text. Write it in quotes, as \
       \"{{X}}\"."
    (asks_for_the_secret ^ "  registry_user: {{X}}\n");
  check_message
    "an unquoted placeholder beside text says to quote the whole value"
    ~expected:
      "service.registry_user, line 3, column 18: the placeholder for X is not \
       in quotes, so YAML does not read it as text. Write the whole value in \
       quotes, with the placeholder as \"{{X}}\" inside it."
    (asks_for_the_secret ^ "  registry_user: abc{{X}}\n");
  check_message "a placeholder in a key names the mapping, not the key"
    ~expected:
      "service.env_vars, line 4, column 5: a key holds a placeholder. Keys are \
       read as written and never filled in; write the key itself."
    (asks_for_the_secret ^ "  env_vars:\n    \"{{K}}\": v\n");
  check_message "a malformed placeholder says what a placeholder is"
    ~expected:
      "service.registry_user, line 3, column 18: the value holds \"{{\" that \
       does not open a placeholder. A placeholder is \"{{NAME}}\" or \
       \"{{{NAME}}}\", where NAME is letters, digits and underscores and does \
       not start with a digit."
    (asks_for_the_secret ^ "  registry_user: \"pre-{{X-Y}}\"\n");
  check_message "a placeholder in a field that takes no string"
    ~expected:
      "service.port, line 3, column 9: this is not a field that takes a \
       placeholder (check the spelling)."
    (asks_for_the_secret ^ "  port: \"{{P}}\"\n");
  check_message "a refusal at the top level names it"
    ~expected:
      "the top level, line 1, column 1: this is not a field that takes a \
       placeholder (check the spelling)."
    "\"{{SECRET}}\"\n";
  check_message "a missing variable is named with its place"
    ~expected:
      "bondi.yaml asks for environment variables that are not set. Set them \
       and run again.\n\
       X: service.registry_user, line 3, column 18"
    (asks_for_the_secret ^ "  registry_user: \"{{X}}\"\n");
  check_message "a parse error on a line holding {{ adds the quoting hint"
    ~expected:
      "bondi.yaml is not valid YAML: did not find expected key. Reading \
       stopped at line 3, column 23. That line holds \"{{\": a placeholder \
       goes inside a quoted value, as in \"{{NAME}}\"."
    (asks_for_the_secret ^ "  registry_user: {{X}} tail\n");
  check_message "a parse error on a line with no {{ has no hint"
    ~expected:
      "bondi.yaml is not valid YAML: did not find expected key. Reading \
       stopped at line 3, column 21."
    (asks_for_the_secret ^ "  registry_user: \"x\" tail\n");
  (* The library quotes the offending byte of the source for a reader error,
     here a byte inside a value. The reader fails before the first event, so
     this is also the refusal placed nowhere. *)
  check_message "a reader error quotes no byte of the source"
    ~expected:"bondi.yaml is not valid YAML: invalid leading UTF-8 octet."
    "service:\n  registry_pass: \"s3cr\xfft\"\n"

(* Through the read itself, as a command reads [bondi.yaml]: the environment is
   passed in as plain data and the manifest also asks for the secret, so a
   refusal that echoed a value would hold it. *)
let contains_sub s sub =
  let n = String.length sub in
  let rec go i =
    i + n <= String.length s && (String.sub s i n = sub || go (i + 1))
  in
  go 0

let read_manifest registry_user =
  Printf.sprintf
    {|service:
  name: my-app
  image: registry.example.com/app
  registry_user: %s
  registry_pass: "{{SECRET}}"
  env_vars: {}
  servers:
    - ip_address: 1.2.3.4

bondi_server:
  version: 0.1.0
|}
    registry_user

let read_registry_user ~env registry_user =
  match Config_file.of_text ~env (read_manifest registry_user) with
  | Error message -> Error message
  | Ok config -> (
      match config.user_service with
      | None -> Error "the manifest read with no service"
      | Some service -> Ok service.registry_user)

let test_read_unset_variable_is_a_value () =
  check
    (result (option string) string)
    "an unset variable is refused by name and place"
    (Error
       "bondi.yaml asks for environment variables that are not set. Set them \
        and run again.\n\
        X: service.registry_user, line 4, column 18")
    (read_registry_user ~env:[ ("SECRET", secret) ] {|"{{X}}"|})

(* Nothing is refused here, so the secret plays no part; a plain value stands in
   for it, and the ampersand is the only character a reader could change. *)
let test_read_ampersand_arrives () =
  check
    (result (option string) string)
    "an ampersand arrives as written" (Ok (Some "a&b"))
    (read_registry_user ~env:[ ("SECRET", "s"); ("X", "a&b") ] {|"{{X}}"|})

(* An alert-sink URL holds credentials, which USAGE tells operators to put in a
   placeholder; the refusal for a plaintext sink must not print the filled URL. *)
let test_read_sink_refusal_omits_token () =
  (* Plain characters, so %S escaping cannot hide the token from the search. *)
  let token = "tok3n-s3cret" in
  let text =
    {|service:
  name: my-app
  image: registry.example.com/app
  registry_user: u
  registry_pass: p
  env_vars: {}
  servers:
    - ip_address: 1.2.3.4

bondi_server:
  version: 0.1.0

cron_jobs:
  - name: job
    image: registry.example.com/job
    schedule: "0 * * * *"
    alert_sinks:
      critical:
        - "http://hooks.example.com/{{TOKEN}}"
    server:
      ip_address: 1.2.3.4
      ssh:
        user: root
|}
  in
  match Config_file.of_text ~env:[ ("TOKEN", token) ] text with
  | Ok _ -> fail "a plaintext sink url should be refused"
  | Error message ->
      let rec contains i =
        i + String.length token <= String.length message
        && (String.equal (String.sub message i (String.length token)) token
           || contains (i + 1))
      in
      check bool "the refusal does not print the token" false (contains 0);
      check bool "the refusal still says what is wrong" true
        (contains_sub message "must use https")

let () =
  run "Template_error"
    [
      ( "message",
        [ test_case "one sentence per variant" `Quick test_message_per_variant ]
      );
      ( "read",
        [
          test_case "an unset variable is a value, not an exception" `Quick
            test_read_unset_variable_is_a_value;
          test_case "an ampersand arrives as written" `Quick
            test_read_ampersand_arrives;
          test_case "a sink refusal omits the token" `Quick
            test_read_sink_refusal_omits_token;
        ] );
    ]
