type step = Key of string | Index of int
type path = step list

(* One step of a row: a named key, any key of a map, or any entry of a list. *)
type pattern = Field of string | Any_key | Any_index

(* Every string field of the configuration record, by block. A new string
   field is added here in the change that adds it to the record; until then a
   placeholder in it is refused rather than decoded. The retired keys are
   absent: a manifest declaring one is refused before substitution. *)
let rows =
  let under block fields = List.map (fun row -> block @ row) fields in
  List.concat
    [
      under [ Field "service" ]
        [
          [ Field "name" ];
          [ Field "image" ];
          [ Field "registry_user" ];
          [ Field "registry_pass" ];
          [ Field "deployment_strategy" ];
          [ Field "env_vars"; Any_key ];
          [ Field "servers"; Any_index; Field "ip_address" ];
          [ Field "servers"; Any_index; Field "ssh"; Field "user" ];
          [
            Field "servers";
            Any_index;
            Field "ssh";
            Field "private_key_contents";
          ];
          [ Field "servers"; Any_index; Field "ssh"; Field "private_key_pass" ];
          [ Field "volumes"; Any_index; Field "host" ];
          [ Field "volumes"; Any_index; Field "container" ];
        ];
      under [ Field "bondi_server" ] [ [ Field "version" ] ];
      under [ Field "traefik" ]
        [
          [ Field "domain_name" ];
          [ Field "image" ];
          [ Field "acme_email" ];
          [ Field "acme_ca_server" ];
        ];
      under
        [ Field "cron_jobs"; Any_index ]
        [
          [ Field "name" ];
          [ Field "image" ];
          [ Field "schedule" ];
          [ Field "network" ];
          [ Field "env_vars"; Any_key ];
          [ Field "secret_env_vars"; Any_key ];
          [ Field "registry_user" ];
          [ Field "registry_pass" ];
          [ Field "alert_sinks"; Field "critical"; Any_index ];
          [ Field "alert_sinks"; Field "failure"; Any_index ];
          [ Field "server"; Field "ip_address" ];
          [ Field "server"; Field "ssh"; Field "user" ];
          [ Field "server"; Field "ssh"; Field "private_key_contents" ];
          [ Field "server"; Field "ssh"; Field "private_key_pass" ];
        ];
      under [ Field "alloy" ]
        [
          [ Field "image" ];
          [ Field "collect" ];
          [ Field "labels"; Any_key ];
          [ Field "grafana_cloud"; Field "instance_id" ];
          [ Field "grafana_cloud"; Field "api_key" ];
          [ Field "grafana_cloud"; Field "endpoint" ];
        ];
      under
        [ Field "managed_containers"; Any_index ]
        [
          [ Field "name" ];
          [ Field "image" ];
          [ Field "tag" ];
          [ Field "restart" ];
          [ Field "network" ];
          [ Field "ports"; Any_index ];
          [ Field "env_vars"; Any_key ];
          [ Field "secret_env_vars"; Any_key ];
        ];
    ]

let step_matches pattern step =
  match (pattern, step) with
  | Field name, Key key -> String.equal name key
  | Any_key, Key _ -> true
  | Any_index, Index _ -> true
  | Field _, Index _
  | Any_key, Index _
  | Any_index, Key _ ->
      false

(* A row matches a path of exactly its length, so a row's prefix (the map or
   record holding a string) and its extension (below a string) both fail. *)
let rec row_matches row path =
  match (row, path) with
  | [], [] -> true
  | pattern :: row_rest, step :: path_rest ->
      step_matches pattern step && row_matches row_rest path_rest
  | [], _ :: _
  | _ :: _, [] ->
      false

let accepts path = List.exists (fun row -> row_matches row path) rows

let step_to_string step =
  match step with
  | Key key -> "." ^ key
  | Index index -> Printf.sprintf "[%d]" index

let to_string path =
  match path with
  | [] -> ""
  | Key key :: rest -> key ^ String.concat "" (List.map step_to_string rest)
  | Index _ :: _ as steps -> String.concat "" (List.map step_to_string steps)
