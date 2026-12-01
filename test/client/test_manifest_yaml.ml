open Alcotest
module Manifest_yaml = Bondi_client.Manifest_yaml

let parsed text =
  match Manifest_yaml.parse text with
  | Ok node -> node
  | Error { reason; _ } ->
      fail (Printf.sprintf "expected %S to parse, got: %s" text reason)

let refused text =
  match Manifest_yaml.parse text with
  | Ok _ -> fail (Printf.sprintf "expected %S to be refused" text)
  | Error error -> error

let style_name (style : Manifest_yaml.style) =
  match style with
  | Plain -> "Plain"
  | Single_quoted -> "Single_quoted"
  | Double_quoted -> "Double_quoted"
  | Literal -> "Literal"
  | Folded -> "Folded"

let rec show (node : Manifest_yaml.node) =
  let at ({ line; column } : Manifest_yaml.position) =
    Printf.sprintf "@%d:%d" line column
  in
  match node with
  | Scalar { text; style; plain_implicit; quoted_implicit; at = p } ->
      Printf.sprintf "Scalar(%S %s pi=%b qi=%b %s)" text (style_name style)
        plain_implicit quoted_implicit (at p)
  | Sequence { items; flow; at = p } ->
      Printf.sprintf "Sequence(flow=%b %s [%s])" flow (at p)
        (String.concat "; " (List.map show items))
  | Mapping { entries; flow; at = p } ->
      Printf.sprintf "Mapping(flow=%b %s {%s})" flow (at p)
        (String.concat "; "
           (List.map (fun (k, v) -> show k ^ " => " ^ show v) entries))

let node_t = testable (fun ppf node -> Fmt.string ppf (show node)) ( = )

let position_t =
  testable
    (fun ppf ({ line; column } : Manifest_yaml.position) ->
      Fmt.pf ppf "%d:%d" line column)
    ( = )

(* Constructors for expected trees. Every position below was observed from the
   library's own event stream (yaml 3.2.0) and converted to 1-based. *)
let pos line column : Manifest_yaml.position = { line; column }

let plain text at : Manifest_yaml.node =
  Scalar
    { text; style = Plain; plain_implicit = true; quoted_implicit = false; at }

let flow_map entries at : Manifest_yaml.node =
  Mapping { entries; flow = true; at }

let block_map entries at : Manifest_yaml.node =
  Mapping { entries; flow = false; at }

let root_value node =
  match node with
  | Manifest_yaml.Mapping { entries = [ (_, value) ]; _ } -> value
  | Scalar _
  | Sequence _
  | Mapping _ ->
      fail (Printf.sprintf "expected a one-entry mapping, got %s" (show node))

let test_scalar_positions_and_styles () =
  let text = "a: plain\nb: 'sq'\nc: \"dq\"\nd: |\n  lit\ne: >\n  fold\n" in
  let scalar text style at : Manifest_yaml.node =
    let quoted =
      match style with
      | Manifest_yaml.Plain -> false
      | Single_quoted
      | Double_quoted
      | Literal
      | Folded ->
          true
    in
    Scalar
      { text; style; plain_implicit = not quoted; quoted_implicit = quoted; at }
  in
  check node_t "each scalar's style and the place it starts"
    (block_map
       [
         (plain "a" (pos 1 1), scalar "plain" Plain (pos 1 4));
         (plain "b" (pos 2 1), scalar "sq" Single_quoted (pos 2 4));
         (plain "c" (pos 3 1), scalar "dq" Double_quoted (pos 3 4));
         (plain "d" (pos 4 1), scalar "lit\n" Literal (pos 4 4));
         (plain "e" (pos 6 1), scalar "fold\n" Folded (pos 6 4));
       ]
       (pos 1 1))
    (parsed text)

(* The shapes an unquoted placeholder parses into, as the library's event
   stream reports them: a flow mapping whose only key is a flow mapping, each
   value a plain empty scalar. *)
let test_unquoted_placeholder_events () =
  check node_t "b: {{X}} is a flow mapping nested two deep"
    (flow_map
       [
         ( flow_map [ (plain "X" (pos 1 6), plain "" (pos 1 7)) ] (pos 1 5),
           plain "" (pos 1 8) );
       ]
       (pos 1 4))
    (root_value (parsed "b: {{X}}"));
  check node_t "b: {{{X}}} is a flow mapping nested three deep"
    (flow_map
       [
         ( flow_map
             [
               ( flow_map [ (plain "X" (pos 1 7), plain "" (pos 1 8)) ] (pos 1 6),
                 plain "" (pos 1 9) );
             ]
             (pos 1 5),
           plain "" (pos 1 10) );
       ]
       (pos 1 4))
    (root_value (parsed "b: {{{X}}}"));
  check node_t "b: {{ X }} is the same shape as b: {{X}}"
    (flow_map
       [
         ( flow_map [ (plain "X" (pos 1 7), plain "" (pos 1 9)) ] (pos 1 5),
           plain "" (pos 1 10) );
       ]
       (pos 1 4))
    (root_value (parsed "b: {{ X }}"));
  check node_t "a: [ {{X}} ] holds the same shape inside a flow sequence"
    (Sequence
       {
         items =
           [
             flow_map
               [
                 ( flow_map
                     [ (plain "X" (pos 1 8), plain "" (pos 1 9)) ]
                     (pos 1 7),
                   plain "" (pos 1 10) );
               ]
               (pos 1 6);
           ];
         flow = true;
         at = pos 1 4;
       })
    (root_value (parsed "a: [ {{X}} ]"))

let rec texts (node : Manifest_yaml.node) =
  match node with
  | Scalar { text; _ } -> [ text ]
  | Sequence { items; _ } -> List.concat_map texts items
  | Mapping { entries; _ } ->
      List.concat_map (fun (k, v) -> texts k @ texts v) entries

let holds_braces node =
  List.exists (Bondi_common.String_utils.contains ~needle:"{{") (texts node)

let test_comment_is_absent () =
  check bool "a placeholder in a comment reaches no node" false
    (holds_braces (parsed "a: 1 # {{X}}\n# {{Y}}\nb: 2\n"));
  (* The same line with the comment marker inside quotes is text, and the same
     search finds it: the absence above is the comment's, not the search's. *)
  check bool "the same placeholder inside a quoted scalar is found" true
    (holds_braces (parsed "a: \"1 # {{X}}\"\n# {{Y}}\nb: 2\n"))

let test_alias_refused () =
  let error = refused "a: &x 1\nb: *x\n" in
  check (option position_t) "the refusal names the alias"
    (Some (pos 2 4))
    error.after;
  check node_t "an anchor no alias refers to parses, and is dropped"
    (block_map
       [
         (plain "a" (pos 1 1), plain "1" (pos 1 4));
         (plain "b" (pos 2 1), plain "2" (pos 2 4));
       ]
       (pos 1 1))
    (parsed "a: &x 1\nb: 2\n")

let test_parse_error_names_line_after_last_event () =
  let error = refused "a:\n  b: {{X}} tail\n" in
  check (option position_t) "the error names the end of the last event parsed"
    (Some (pos 2 11))
    error.after;
  check bool "and records that the line it names holds {{" true
    error.line_holds_braces;
  let twin = refused "a:\n  b: \"x\" tail\n" in
  check (option position_t) "the twin's error names the same line"
    (Some (pos 2 9))
    twin.after;
  check bool "and records that the line holds no {{" false
    twin.line_holds_braces

(* The library wraps its description of a failure with the byte and offset it
   stopped at. For a reader error that byte is the source's own, read from
   inside whatever value the reader was in, so only the description is kept.
   The second case's description itself ends in the word that opens the wrapper,
   and is kept whole. *)
let test_library_error_keeps_only_its_description () =
  check string "a reader error keeps no byte of the source"
    "invalid leading UTF-8 octet" (refused "a: \"s3cr\xfft\"\n").reason;
  check string "a description ending in \"character\" is kept whole"
    "found unknown escape character" (refused "a: \"\\q\"\n").reason;
  check string "a parser error keeps its description"
    "did not find expected node content" (refused "a: [\n").reason

(* The line is counted the way the library counts it, which treats CR, CRLF,
   NEL, LS and PS as breaks as well as LF. Counting LF alone would read the
   wrong line and lose the hint. *)
let test_parse_error_counts_every_line_break () =
  let error =
    refused "a: 1\r\nb: 2\rc: 3\xc2\x85d: 4\xe2\x80\xa8e: {{X}} tail\n"
  in
  check (option position_t) "the library's line" (Some (pos 5 9)) error.after;
  check bool "the hint reads that same line" true error.line_holds_braces

(* -- The same JSON as today ------------------------------------------------ *)

let after_prefix ~prefix line =
  match Bondi_common.String_utils.starts_with ~prefix line with
  | true ->
      Some
        (String.sub line (String.length prefix)
           (String.length line - String.length prefix))
  | false -> None

(* Each [cat > bondi.yaml <<DELIM] in a cram file, its body with the cram
   prefix removed, up to the line holding only [DELIM]. A body line without the
   prefix is a shape this reader does not know, and fails the test rather than
   ending the manifest early. *)
let cram_manifests file =
  let lines =
    String.split_on_char '\n'
      (In_channel.with_open_bin file In_channel.input_all)
  in
  let delimiter line =
    List.find_map
      (fun prefix -> after_prefix ~prefix line)
      [ "  $ cat > bondi.yaml <<"; "  > cat > bondi.yaml <<" ]
    |> Option.map (fun word ->
        String.trim word |> String.split_on_char '\'' |> String.concat "")
  in
  let body_prefix = "  > " in
  let rec outside acc = function
    | [] -> List.rev acc
    | line :: rest -> (
        match delimiter line with
        | Some delim -> inside acc ~delim [] rest
        | None -> outside acc rest)
  and inside acc ~delim body = function
    | [] -> fail (Printf.sprintf "%s: a manifest heredoc never ends" file)
    | line :: rest -> (
        match after_prefix ~prefix:body_prefix line with
        | Some content when content = delim ->
            let manifest = String.concat "\n" (List.rev body) ^ "\n" in
            outside ((file, manifest) :: acc) rest
        | Some content -> inside acc ~delim (content :: body) rest
        | None ->
            fail
              (Printf.sprintf "%s: unexpected line in a manifest heredoc: %S"
                 file line))
  in
  outside [] lines

(* The cram sources, copied beside this suite's build directory by the [deps]
   glob. Dune keeps its own [.cram.*.t] work directories there too, which are
   not sources. *)
let cram_dir = "../cram"

let is_cram_source name =
  Filename.check_suffix name ".t"
  && (not (Bondi_common.String_utils.starts_with ~prefix:"." name))
  && not (Sys.is_directory (Filename.concat cram_dir name))

let all_cram_manifests () =
  Sys.readdir cram_dir
  |> Array.to_list
  |> List.filter is_cram_source
  |> List.sort String.compare
  |> List.concat_map (fun name ->
      cram_manifests (Filename.concat cram_dir name))

(* Shaped like the three manifests Bondi reads in production, every value
   literal: comments, block and flow layout, plain values that resolve to
   numbers, booleans and dotted versions, quoted numbers, escapes, a literal
   block, and hostile characters in every quoting style. *)
let estate_web_service =
  {|# A web service with an alert-check cron job.
service:
  name: web
  deployment_strategy: simple
  image: registry.example.com/acme/web
  port: 7777
  registry_user: "deploy-bot"
  registry_pass: "p&ss<w>rd\"q\\"
  env_vars:
    PORT: "7777"
    # A DSN whose every & matters.
    DB_URL: "postgres://u:p@db.example.com:5432/app?sslmode=verify-full&sslrootcert=/etc/ca.pem"
    SESSION_SECRET: 's3cr&t''quoted'
    DIAGNOSTICS_MAX_ENTRIES: "500"
    TRUSTED_PROXY_CIDRS: "172.18.0.0/16"
  servers:
    - ip_address: "203.0.113.10"
      ssh:
        user: root
        private_key_contents: |
          -----BEGIN OPENSSH PRIVATE KEY-----
          b3BlbnNzaC1rZXktdjEAAAAA
          -----END OPENSSH PRIVATE KEY-----
        private_key_pass: "pa ss # not a comment"

cron_jobs:
  - name: web-alert-check
    image: registry.example.com/acme/web
    schedule: "* * * * *"
    env_vars:
      WEB_MODE: "alert-check"
    secret_env_vars:
      DB_URL: "postgres://u:p@db.example.com/app?a=1&b=2"
      PING_URL: "https://ping.example.com/abc"
    server:
      ip_address: "203.0.113.10"
      ssh:
        user: root
        private_key_contents: "-----BEGIN-----\nAAAA\n-----END-----\n"

bondi_server:
  version: 0.29.0

alloy:
  collect: services_only
  grafana_cloud:
    instance_id: "123456"
    api_key: "glc_abc=="
    endpoint: "https://logs.example.com/loki/api/v1/push"
  labels:
    project: web

traefik:
  domain_name: web.example.com
  image: traefik:v3.6.8
  acme_email: ops@example.com
|}

let estate_cron_only =
  {|bondi_server:
  version: 0.25.1
alloy:
  collect: all
  grafana_cloud:
    instance_id: "987654"
    api_key: "key/with+slash="
    endpoint: "https://logs.example.com/loki/api/v1/push"
  labels:
    project: trading
cron_jobs:
  - name: canary-paper
    image: registry.example.com/acme/canary
    registry_user: "bot"
    registry_pass: "x"
    schedule: "17 * * * *"
    env_vars:
      SERVICE_URL: "https://svc.example.com"
      LOG_FORMAT: logfmt
      FLAG_ON: yes
      FLAG_OFF: "no"
    secret_env_vars:
      KEY_ID: "AK&ID"
      SECRET_KEY: 'sec\ret'
    exit_code_severities:
      critical: [2, 3]
      failure: [1]
    server:
      ip_address: 198.51.100.7
      ssh:
        user: root
  - name: stocks-paper
    image: registry.example.com/acme/stocks
    schedule: "30 12 * * 3"
    env_vars: { RUN_ENV: paper, RATIO: 1.5, COUNT: 10, EMPTY: ~ }
    secret_env_vars:
      TOKEN: >
        folded
        token
    server:
      ip_address: 198.51.100.7
      ssh:
        user: root
|}

let estate_blue_green =
  {|service:
  name: shop
  image: registry.example.com/acme/shop
  port: 7777
  registry_user: "u"
  registry_pass: "p"
  env_vars:
    PORT: "7777"
    SECURE_COOKIE: "true"
    DB_URL: "postgres://u:p@db/shop?x=1&y=2"
    PHOTO_DIR: "/app/photos"
    MODEL: "openai/gpt-4.1-mini"
    PROMPT_VERSION: "v2"
    UNICODE: "café ñandú 日本"
  volumes:
    - host: /srv/shop/photos
      container: /app/photos
      read_only: false
  deployment_strategy: blue-green
  health_timeout: 180
  poll_interval: 1
  servers:
    - ip_address: "192.0.2.5"
      ssh:
        user: root
bondi_server:
  version: 0.33.0
traefik:
  domain_name: shop.example.com
  image: traefik:v3.6.8
  acme_email: ops@example.com
alloy:
  collect: services_only
  grafana_cloud:
    instance_id: "111"
    api_key: "k"
    endpoint: "https://logs.example.com/loki/api/v1/push"
    max_backoff_retries: 0
  labels:
    project: shop
|}

let estate_manifests =
  [
    ("estate: web service", estate_web_service);
    ("estate: cron only", estate_cron_only);
    ("estate: blue-green", estate_blue_green);
  ]

let json_t = testable Yaml.pp Yaml.equal

(* The oracle is the library's own reader, the path every manifest is read
   through today, which shares no code with the walk under test. *)
let same_json_as_today (name, text) =
  let today = Yaml.of_string text in
  let through_tree =
    match Manifest_yaml.parse text with
    | Ok node -> Yaml.to_json (Manifest_yaml.to_yaml node)
    | Error { reason; _ } -> Error (`Msg reason)
  in
  match (today, through_tree) with
  | Ok expected, Ok actual -> check json_t name expected actual
  | Error _, Error _ -> ()
  | Ok _, Error (`Msg reason) ->
      fail
        (Printf.sprintf "%s: read today, refused through the tree: %s" name
           reason)
  | Error (`Msg reason), Ok _ ->
      fail
        (Printf.sprintf "%s: refused today (%s), read through the tree" name
           reason)

let test_same_json_as_today () =
  let crams =
    all_cram_manifests ()
    |> List.filter (fun (_, text) ->
        not (Bondi_common.String_utils.contains ~needle:"{{" text))
  in
  (* A floor, so a glob or an extraction that finds nothing cannot pass. *)
  check bool
    (Printf.sprintf "the cram files yield their manifests, found %d"
       (List.length crams))
    true
    (List.length crams >= 50);
  List.iter same_json_as_today (crams @ estate_manifests)

(* A node's position is where it starts, whichever kind of node it is. *)
let test_position_of () =
  match parsed "a: x\nb: [ y ]\nc: { d: z }\n" with
  | Mapping { entries = [ (_, scalar); (_, sequence); (_, mapping) ]; _ } as
    root ->
      check position_t "a mapping starts at its first key" (pos 1 1)
        (Manifest_yaml.position_of root);
      check position_t "a scalar" (pos 1 4) (Manifest_yaml.position_of scalar);
      check position_t "a flow sequence" (pos 2 4)
        (Manifest_yaml.position_of sequence);
      check position_t "a flow mapping" (pos 3 4)
        (Manifest_yaml.position_of mapping)
  | Scalar _
  | Sequence _
  | Mapping _ ->
      fail "expected three entries"

let () =
  run "Manifest_yaml"
    [
      ("position_of", [ test_case "every node kind" `Quick test_position_of ]);
      ( "parse",
        [
          test_case "scalar positions and styles" `Quick
            test_scalar_positions_and_styles;
          test_case "unquoted placeholder events" `Quick
            test_unquoted_placeholder_events;
          test_case "a comment is absent" `Quick test_comment_is_absent;
          test_case "an alias is refused" `Quick test_alias_refused;
          test_case "a parse error names the line after the last event" `Quick
            test_parse_error_names_line_after_last_event;
          test_case "a parse error counts every line break" `Quick
            test_parse_error_counts_every_line_break;
          test_case "a library error keeps only its description" `Quick
            test_library_error_keeps_only_its_description;
        ] );
      ( "to_yaml",
        [ test_case "the same JSON as today" `Quick test_same_json_as_today ] );
    ]
