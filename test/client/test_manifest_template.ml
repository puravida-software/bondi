open Alcotest
module Manifest_yaml = Bondi_client.Manifest_yaml
module Manifest_template = Bondi_client.Manifest_template
module Template_error = Bondi_client.Template_error

let parsed text =
  match Manifest_yaml.parse text with
  | Ok node -> node
  | Error { reason; _ } ->
      fail (Printf.sprintf "expected %S to parse, got: %s" text reason)

(* A lookup that answers from [table] and records every name it is asked for,
   in the order asked. *)
let recording table =
  let calls = ref [] in
  let lookup name =
    calls := name :: !calls;
    List.assoc_opt name table
  in
  (lookup, fun () -> List.rev !calls)

let at line column : Manifest_yaml.position = { line; column }

let located path line column : Template_error.located =
  { path; at = at line column }

let show_located ({ path; at = { line; column } } : Template_error.located) =
  Printf.sprintf "%s@%d:%d" path line column

let show_error (error : Template_error.t) =
  match error with
  | Yaml_parse { reason; _ } -> "Yaml_parse " ^ reason
  | Unquoted_placeholder { name; alone; where } ->
      Printf.sprintf "Unquoted_placeholder %s alone=%b %s" name alone
        (show_located where)
  | Placeholder_in_key where -> "Placeholder_in_key " ^ show_located where
  | Malformed_placeholder where -> "Malformed_placeholder " ^ show_located where
  | Not_a_text_field where -> "Not_a_text_field " ^ show_located where
  | Missing_variables (first, rest) ->
      "Missing_variables "
      ^ String.concat "; "
          (List.map
             (fun (name, where) -> name ^ " " ^ show_located where)
             (first :: rest))

let error_t = testable (fun ppf e -> Fmt.string ppf (show_error e)) ( = )
let json_t = testable Yaml.pp Yaml.equal

let filled_json ~lookup text =
  match Manifest_template.fill ~lookup (parsed text) with
  | Error error -> fail ("expected a fill, got: " ^ show_error error)
  | Ok node -> (
      match Yaml.to_json (Manifest_yaml.to_yaml node) with
      | Ok json -> json
      | Error (`Msg reason) ->
          fail ("the filled tree did not convert: " ^ reason))

(* The value holds every character YAML or HTML would have read as syntax. *)
let hostile = "a&b<c\"d\\e"

let test_fill_whole_and_embedded () =
  let lookup, _ = recording [ ("X", hostile) ] in
  check json_t "the value arrives whole, embedded and in a block, as set"
    (`O
       [
         ( "service",
           `O
             [
               ("registry_user", `String hostile);
               ("registry_pass", `String ("pre-" ^ hostile ^ "-post"));
               ("env_vars", `O [ ("BLOCK", `String (hostile ^ "\n")) ]);
             ] );
       ])
    (filled_json ~lookup
       "service:\n\
       \  registry_user: \"{{X}}\"\n\
       \  registry_pass: 'pre-{{{X}}}-post'\n\
       \  env_vars:\n\
       \    BLOCK: |\n\
       \      {{X}}\n")

(* A tag written before a quoted value makes the library resolve its type from
   the text. A filled value is text whatever it holds, so a value that reads as
   a number or a boolean still arrives as the string that was set. *)
let test_fill_tagged_value_stays_text () =
  let lookup, _ = recording [ ("N", "2"); ("B", "yes") ] in
  check json_t "a tagged placeholder still fills in a string"
    (`O
       [
         ( "service",
           `O [ ("env_vars", `O [ ("N", `String "2"); ("B", `String "yes") ]) ]
         );
       ])
    (filled_json ~lookup
       "service:\n  env_vars:\n    N: !!str \"{{N}}\"\n    B: !!str \"{{B}}\"\n")

let test_fill_no_rescan () =
  let lookup, calls = recording [ ("X", "{{Y}}") ] in
  check json_t "a value holding a placeholder arrives as that text"
    (`O [ ("service", `O [ ("registry_user", `String "{{Y}}") ]) ])
    (filled_json ~lookup "service:\n  registry_user: \"{{X}}\"\n");
  check (list string) "only the variable written in the manifest is asked for"
    [ "X" ] (calls ())

let test_missing_variables_all_named () =
  let lookup, _ = recording [ ("SECRET", "s3cr&t<\"\\x") ] in
  let text =
    "service:\n\
    \  registry_user: \"{{USER}}\"\n\
    \  registry_pass: \"{{SECRET}}\"\n\
    \  env_vars:\n\
    \    DB_URL: 'pre-{{DB}}-post'\n\
     cron_jobs:\n\
    \  - name: job\n\
    \    secret_env_vars:\n\
    \      TOKEN: \"{{{TOKEN}}}\"\n"
  in
  let error =
    match Manifest_template.fill ~lookup (parsed text) with
    | Ok _ -> fail "expected the unset variables to be refused"
    | Error error -> error
  in
  check error_t "every unset variable, in file order, with its place"
    (Missing_variables
       ( ("USER", located "service.registry_user" 2 18),
         [
           ("DB", located "service.env_vars.DB_URL" 5 13);
           ("TOKEN", located "cron_jobs[0].secret_env_vars.TOKEN" 9 14);
         ] ))
    error;
  check string "one message names all three"
    "bondi.yaml asks for environment variables that are not set. Set them and \
     run again.\n\
     USER: service.registry_user, line 2, column 18\n\
     DB: service.env_vars.DB_URL, line 5, column 13\n\
     TOKEN: cron_jobs[0].secret_env_vars.TOKEN, line 9, column 14"
    (Template_error.message error)

(* Each refused manifest beside its twin written as it should be. The twin is
   what shows the refusal is the shape's: the same field, the same variable,
   filled in once quoted and in a field that takes a string. *)
let shape_cases : (string * string * Template_error.t * string * string) list =
  [
    ( "unquoted {{X}}",
      "service:\n  registry_user: {{X}}\n",
      Unquoted_placeholder
        {
          name = "X";
          alone = true;
          where = located "service.registry_user" 2 18;
        },
      "service:\n  registry_user: \"{{X}}\"\n",
      "X" );
    ( "unquoted {{{X}}}",
      "service:\n  registry_user: {{{X}}}\n",
      Unquoted_placeholder
        {
          name = "X";
          alone = true;
          where = located "service.registry_user" 2 18;
        },
      "service:\n  registry_user: \"{{{X}}}\"\n",
      "X" );
    ( "a placeholder in plain text",
      "service:\n  registry_user: abc{{X}}\n",
      Unquoted_placeholder
        {
          name = "X";
          alone = false;
          where = located "service.registry_user" 2 18;
        },
      "service:\n  registry_user: \"abc{{X}}\"\n",
      "X" );
    ( "unquoted in a flow sequence",
      "cron_jobs:\n  - alert_sinks:\n      critical: [ {{X}} ]\n",
      Unquoted_placeholder
        {
          name = "X";
          alone = true;
          where = located "cron_jobs[0].alert_sinks.critical[0]" 3 19;
        },
      "cron_jobs:\n  - alert_sinks:\n      critical: [ \"{{X}}\" ]\n",
      "X" );
    ( "a quoted placeholder in a key",
      "service:\n  env_vars:\n    \"{{K}}\": v\n",
      Placeholder_in_key (located "service.env_vars" 3 5),
      "service:\n  env_vars:\n    K: \"{{K}}\"\n",
      "K" );
    ( "an unquoted placeholder in a key",
      "service:\n  env_vars:\n    {{K}}: v\n",
      Placeholder_in_key (located "service.env_vars" 3 5),
      "service:\n  env_vars:\n    K: \"{{K}}\"\n",
      "K" );
    ( "a malformed placeholder",
      "service:\n  registry_user: \"{{X-Y}}\"\n",
      Malformed_placeholder (located "service.registry_user" 2 18),
      "service:\n  registry_user: \"{{X_Y}}\"\n",
      "X_Y" );
    ( "an unquoted malformed placeholder",
      "service:\n  registry_user: {{X-Y}}\n",
      Malformed_placeholder (located "service.registry_user" 2 18),
      "service:\n  registry_user: \"{{X_Y}}\"\n",
      "X_Y" );
    ( "a quoted placeholder in a number field",
      "service:\n  port: \"{{P}}\"\n",
      Not_a_text_field (located "service.port" 2 9),
      "service:\n  registry_pass: \"{{P}}\"\n",
      "P" );
    ( "a malformed quoted placeholder in a number field",
      "service:\n  port: \"{{X-Y}}\"\n",
      Not_a_text_field (located "service.port" 2 9),
      "service:\n  registry_pass: \"{{X_Y}}\"\n",
      "X_Y" );
    ( "a malformed unquoted placeholder in a number field",
      "service:\n  port: {{X-Y}}\n",
      Not_a_text_field (located "service.port" 2 9),
      "service:\n  registry_pass: \"{{X_Y}}\"\n",
      "X_Y" );
    ( "an unquoted placeholder in a number field",
      "service:\n  port: {{P}}\n",
      Not_a_text_field (located "service.port" 2 9),
      "service:\n  registry_pass: \"{{P}}\"\n",
      "P" );
  ]

let test_check_shape_refusals () =
  List.iter
    (fun (name, refused, expected, twin, variable) ->
      let table = [ ("X", "v"); ("K", "v"); ("X_Y", "v"); ("P", "v") ] in
      check (result unit error_t)
        (name ^ ": check_shape refuses it")
        (Error expected)
        (Manifest_template.check_shape (parsed refused));
      let lookup, calls = recording table in
      (match Manifest_template.fill ~lookup (parsed refused) with
      | Ok _ -> Alcotest.fail (name ^ ": fill accepted it")
      | Error error ->
          check error_t (name ^ ": fill refuses it the same way") expected error);
      check (list string) (name ^ ": no variable is looked up") [] (calls ());
      check (result unit error_t)
        (name ^ ": the twin passes check_shape")
        (Ok ())
        (Manifest_template.check_shape (parsed twin));
      let lookup, calls = recording table in
      (match Manifest_template.fill ~lookup (parsed twin) with
      | Ok _ -> ()
      | Error error ->
          fail (name ^ ": expected the twin to fill, got: " ^ show_error error));
      check (list string)
        (name ^ ": the twin looks its variable up")
        [ variable ] (calls ()))
    shape_cases

let test_comment_variable_not_required () =
  let lookup, calls = recording [ ("SET", "v") ] in
  check json_t "a manifest whose only unset placeholder is in a comment fills"
    (`O [ ("service", `O [ ("registry_user", `String "v") ]) ])
    (filled_json ~lookup
       "service:\n  registry_user: \"{{SET}}\" # {{UNSET}}\n# {{UNSET}}\n");
  check (list string) "only the placeholder outside the comment is looked up"
    [ "SET" ] (calls ())

let () =
  run "Manifest_template"
    [
      ( "fill",
        [
          test_case "whole and embedded" `Quick test_fill_whole_and_embedded;
          test_case "a tagged value stays text" `Quick
            test_fill_tagged_value_stays_text;
          test_case "no rescan" `Quick test_fill_no_rescan;
          test_case "missing variables, all named" `Quick
            test_missing_variables_all_named;
          test_case "a variable only in a comment is not required" `Quick
            test_comment_variable_not_required;
        ] );
      ("check_shape", [ test_case "refusals" `Quick test_check_shape_refusals ]);
    ]
