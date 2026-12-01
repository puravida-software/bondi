open Alcotest
module Text_field = Bondi_client.Text_field

(* The table of fields a placeholder may fill, restated here from the
   configuration record's string fields rather than read from the module, so a
   row dropped from the module fails this suite. [[]] stands for any list entry
   and [*] for any map key. *)
let table =
  [
    ( "service",
      [
        "name";
        "image";
        "registry_user";
        "registry_pass";
        "deployment_strategy";
        "env_vars.*";
        "servers[].ip_address";
        "servers[].ssh.user";
        "servers[].ssh.private_key_contents";
        "servers[].ssh.private_key_pass";
        "volumes[].host";
        "volumes[].container";
      ] );
    ("bondi_server", [ "version" ]);
    ("traefik", [ "domain_name"; "image"; "acme_email"; "acme_ca_server" ]);
    ( "cron_jobs[]",
      [
        "name";
        "image";
        "schedule";
        "network";
        "env_vars.*";
        "secret_env_vars.*";
        "registry_user";
        "registry_pass";
        "alert_sinks.critical[]";
        "alert_sinks.failure[]";
        "server.ip_address";
        "server.ssh.user";
        "server.ssh.private_key_contents";
        "server.ssh.private_key_pass";
      ] );
    ( "alloy",
      [
        "image";
        "collect";
        "labels.*";
        "grafana_cloud.instance_id";
        "grafana_cloud.api_key";
        "grafana_cloud.endpoint";
      ] );
    ( "managed_containers[]",
      [
        "name";
        "image";
        "tag";
        "restart";
        "network";
        "ports[]";
        "env_vars.*";
        "secret_env_vars.*";
      ] );
  ]

(* One dotted segment as steps: [name[]] is the key then an entry (index 3, so
   an allow-list matching only the first entry fails), [name[N]] the key then
   entry N, and [*] a map key no row names. *)
let steps_of_segment segment : Text_field.step list =
  match String.index_opt segment '[' with
  | None -> (
      match segment with
      | "*" -> [ Key "ANY" ]
      | key -> [ Key key ])
  | Some bracket -> (
      let key = String.sub segment 0 bracket in
      let inside =
        String.sub segment (bracket + 1) (String.length segment - bracket - 2)
      in
      match inside with
      | "" -> [ Key key; Index 3 ]
      | digits -> [ Key key; Index (int_of_string digits) ])

let path_of notation =
  List.concat_map steps_of_segment (String.split_on_char '.' notation)

let rows =
  List.concat_map
    (fun (block, fields) -> List.map (fun field -> block ^ "." ^ field) fields)
    table

let accepted notation =
  check bool
    (Printf.sprintf "%s is a text field" notation)
    true
    (Text_field.accepts (path_of notation))

let refused notation =
  check bool
    (Printf.sprintf "%s is not a text field" notation)
    false
    (Text_field.accepts (path_of notation))

let test_text_field_rows () =
  (* A floor, so a table that lost rows in transcription cannot pass. *)
  check int "every row of the table is checked" 45 (List.length rows);
  List.iter accepted rows;
  accepted "cron_jobs[3].secret_env_vars.ANY";
  accepted "managed_containers[0].ports[2]";
  accepted "service.servers[0].ssh.private_key_pass"

let test_text_field_non_rows () =
  List.iter refused
    [
      "service.port";
      "service.health_timeout";
      "service.poll_interval";
      "service.logs";
      "service.volumes[0].read_only";
      "alloy.grafana_cloud.max_backoff_retries";
      "cron_jobs[0].exit_code_severities.critical[0]";
      "service.new_field";
      (* A row's prefix is a map or a record, not a string. *)
      "service.env_vars";
      "service";
      (* A row's extension is below a string, where nothing is. *)
      "service.name.extra";
      (* A list entry addressed as a key is not the row's path. *)
      "service.servers.ip_address";
    ];
  (* The affirmative arm on the same blocks: their string fields are accepted. *)
  accepted "service.name";
  accepted "service.volumes[0].host";
  accepted "alloy.grafana_cloud.api_key";
  accepted "cron_jobs[0].alert_sinks.critical[0]"

let test_path_to_string () =
  check string "steps print as a refusal names them"
    "cron_jobs[1].secret_env_vars.KEY"
    (Text_field.to_string
       [ Key "cron_jobs"; Index 1; Key "secret_env_vars"; Key "KEY" ])

(* Every field of the record set, so the walk below meets every string the
   record can hold. A field added to [Config_file] and left out of this fixture
   is not walked; one added here and left out of [Text_field.rows] fails. *)
let populated =
  {|service:
  name: web
  image: registry.example.com/web
  port: 8080
  registry_user: u
  registry_pass: p
  env_vars:
    K: v
  servers:
    - ip_address: 1.2.3.4
      ssh:
        user: root
        private_key_contents: k
        private_key_pass: s
  deployment_strategy: blue-green
  health_timeout: 30
  poll_interval: 2
  logs: true
  volumes:
    - host: /srv/web/data
      container: /data
      read_only: false
bondi_server:
  version: 0.1.0
traefik:
  domain_name: example.com
  image: traefik
  acme_email: ops@example.com
  acme_ca_server: https://acme-staging-v02.api.letsencrypt.org/directory
cron_jobs:
  - name: job
    image: registry.example.com/job
    schedule: "0 * * * *"
    network: bondi-network
    env_vars:
      K: v
    secret_env_vars:
      S: v
    registry_user: u
    registry_pass: p
    alert_sinks:
      critical:
        - https://hooks.example.com/a
      failure:
        - https://hooks.example.com/b
    exit_code_severities:
      critical:
        - 70
    server:
      ip_address: 1.2.3.4
      ssh:
        user: root
        private_key_contents: k
        private_key_pass: s
alloy:
  image: grafana/alloy
  collect: all
  labels:
    L: v
  grafana_cloud:
    instance_id: "1"
    api_key: key
    endpoint: https://logs.example.com/loki/api/v1/push
    max_backoff_retries: 3
managed_containers:
  - name: db
    image: postgres
    tag: "16"
    restart: unless-stopped
    network: bondi-network
    ports:
      - "5432:5432"
    env_vars:
      K: v
    secret_env_vars:
      S: v
|}

(* Paths of string leaves that are deliberately not placeholder fields, as
   [Text_field.to_string] prints them, each with the reason a placeholder there
   would be wrong. Empty today: the enumerations (severity codes) are numbers,
   not strings. *)
let deliberately_literal : string list = []

let rec string_leaves path (json : Yojson.Safe.t) =
  match json with
  | `String _ -> [ List.rev path ]
  | `Assoc fields ->
      List.concat_map
        (fun (key, value) -> string_leaves (Text_field.Key key :: path) value)
        fields
  | `List items ->
      List.concat
        (List.mapi
           (fun i value -> string_leaves (Text_field.Index i :: path) value)
           items)
  | `Null
  | `Bool _
  | `Int _
  | `Intlit _
  | `Float _ ->
      []

let test_every_string_field_is_a_row_or_literal () =
  match Bondi_client.Config_file.of_text ~env:[] populated with
  | Error message -> fail ("the populated fixture should read: " ^ message)
  | Ok config ->
      let leaves =
        string_leaves [] (Bondi_client.Config_file.to_yojson config)
      in
      check bool "the walk met string fields" true (List.length leaves > 40);
      List.iter
        (fun leaf ->
          let notation = Text_field.to_string leaf in
          check bool
            (notation ^ " is a Text_field row or deliberately literal")
            true
            (Text_field.accepts leaf || List.mem notation deliberately_literal))
        leaves

let () =
  run "Text_field"
    [
      ( "accepts",
        [
          test_case "rows" `Quick test_text_field_rows;
          test_case "non-rows" `Quick test_text_field_non_rows;
          test_case "every string field of the record" `Quick
            test_every_string_field_is_a_row_or_literal;
        ] );
      ("to_string", [ test_case "path to string" `Quick test_path_to_string ]);
    ]
