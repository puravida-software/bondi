include Bondi_common.Json_utils

(* Both key fields are absent when a manifest declines to carry key material,
   which is a legitimate shape rather than an omission: a developer should not
   paste a private key into a configuration file to use a credential they
   already hold, and a hardware-backed key cannot be carried as a string at all.
   A block naming only a [user] is what such a manifest looks like, and it is
   what `bondi init` now scaffolds.

   Declared optional rather than removed, because parsing is strict and every
   manifest in the estate sets both fields today; a removed field would stop
   every one of them from decoding.

   [None] is the absence of the field, and it is not the same value as
   [Some ""]. The alternative -- a plain [string] defaulted to [""] -- would put
   a sentinel where the absence belongs, which is the distinction between "not
   set" and "set to empty" placed beyond the type's reach and re-derived by
   every reader. Nothing here has to collapse the two: [Private_key.passphrase]
   already answers [None] for the empty string, so an absent field and an empty
   one reach the same resolution without a second emptiness test. *)
type server_ssh = {
  user : string;
  private_key_contents : string option; [@default None]
  private_key_pass : string option; [@default None]
}
[@@deriving yojson]

type server = { ip_address : string; ssh : server_ssh option [@default None] }
[@@deriving yojson]

(* The mounts a service declares, decoded by [Bind_mount]'s own list codec so
   that bondi.yaml and the deploy payload hold one definition of a well-formed
   mount. Named so the deriver finds the codec below by its name. *)
type volumes = Bondi_common.Bind_mount.t list

let volumes_of_yojson = Bondi_common.Bind_mount.list_of_yojson
let volumes_to_yojson = Bondi_common.Bind_mount.list_to_yojson

module Image_reference = Bondi_common.Image_reference

(* Every image the file names is decoded through the reference type the
   orchestrator decodes its payload with, so a reference this client accepts is
   one the server splits the same way, and one it refuses is refused here,
   before any server is contacted.

   The refusal names the field and echoes the value. Unlike the orchestrator's
   refusal, which reaches logs and cron mail and so leaves the value out, this
   one is printed only to the terminal of the operator who wrote the file, and
   the value is what tells them which line to fix. *)
let reference_of_yojson ~field = function
  | `String text -> (
      match Image_reference.of_string text with
      | Ok reference -> Ok reference
      | Error (Image_reference.Empty | Image_reference.Malformed _) ->
          Error (Printf.sprintf "%s %S is not an image reference" field text))
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as
    other ->
      Error
        (Printf.sprintf "%s must be a string, got %s" field
           (Yojson.Safe.to_string other))

(* The service's image and each cron job's are names the deploy appends the
   command line's tag to, so a tag or a digest written here has nowhere to go:
   the composed reference would carry two. Refused here rather than when the
   tag is appended, so the message can say which field to change. *)
let untagged_name_of_yojson ~field json =
  let ( let* ) = Result.bind in
  let* reference = reference_of_yojson ~field json in
  match (Image_reference.tag reference, Image_reference.digest reference) with
  | None, None -> Ok reference
  | Some _, _
  | None, Some _ ->
      Error
        (Printf.sprintf
           "%s %S carries a tag or digest: give the image without one, such as \
            %s, and its tag at deploy time"
           field
           (Image_reference.to_string reference)
           (Image_reference.name reference))

(* One alias per field so the deriver finds each field's own codec by name, and
   each refusal can name the field it came from. *)
type service_image = Image_reference.t

let service_image_of_yojson = untagged_name_of_yojson ~field:"service.image"
let service_image_to_yojson = Image_reference.to_yojson

type traefik_image = Image_reference.t

let traefik_image_of_yojson = reference_of_yojson ~field:"traefik.image"
let traefik_image_to_yojson = Image_reference.to_yojson

type alloy_image = Image_reference.t

let alloy_image_of_yojson = reference_of_yojson ~field:"alloy.image"
let alloy_image_to_yojson = Image_reference.to_yojson

type cron_image = Image_reference.t

let cron_image_of_yojson = untagged_name_of_yojson ~field:"cron_jobs image"
let cron_image_to_yojson = Image_reference.to_yojson

(* The service's router and its load-balancer service are named after it on the
   box, so the name is a segment of a Traefik label key. One that cannot be is
   refused here, naming the field and echoing the value as the image refusals
   above do, rather than by the orchestrator after a session to every box. *)
type service_name = Bondi_common.Router_name.t

let service_name_of_yojson =
  Bondi_common.Router_name.of_yojson ~field:"service.name"

let service_name_to_yojson = Bondi_common.Router_name.to_yojson

(* The ACME directory Traefik orders certificates from. [Acme_ca_server]'s
   refusal quotes the value and restates the rule but names no field, so the
   field is named here. *)
type traefik_acme_ca_server = Bondi_common.Acme_ca_server.t

let traefik_acme_ca_server_of_yojson = function
  | `String text ->
      Bondi_common.Acme_ca_server.of_string text
      |> Result.map_error (fun reason -> "traefik.acme_ca_server " ^ reason)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as
    other ->
      Error
        (Printf.sprintf "traefik.acme_ca_server must be a string, got %s"
           (Yojson.Safe.to_string other))

let traefik_acme_ca_server_to_yojson = Bondi_common.Acme_ca_server.to_yojson

type user_service = {
  name : service_name;
  image : service_image;
  (* The port Traefik routes the domain to. Without [traefik:] nothing routes
     to it and no host port is published, so it may be left out there; with
     [traefik:] its absence is refused by [validate_service_port]. *)
  port : int option; [@default None]
  registry_user : string option; [@default None]
  registry_pass : string option; [@default None]
  env_vars : string_map;
  servers : server list;
  deployment_strategy : string option; [@default None]
  health_timeout : int option; [@default None]
  poll_interval : int option; [@default None]
  logs : bool option; [@default None]
  (* Absent means no mounts, which is what every service had before the field
     existed. A malformed entry refuses the whole file, here, before any server
     is contacted. *)
  volumes : volumes option; [@default None]
}
[@@deriving yojson]

type bondi_server = { version : string } [@@deriving yojson]

type traefik = {
  domain_name : string;
  image : traefik_image;
  acme_email : string;
  (* Absent means Bondi sends Traefik no certificate-server flag, so Traefik's
     own default, Let's Encrypt production, applies. *)
  acme_ca_server : traefik_acme_ca_server option; [@default None]
}
[@@deriving yojson]

module Alert = Bondi_common.Alert

(* Both alert fields reuse the [Alert] codecs so the config record holds
   validated, illegal-state-free values (a sink is https by construction, a
   severity map has no ambiguous code). [Alert.sinks] is used directly because
   [Alert.sinks_of_yojson] already reports a string error the derived record can
   carry; [severity_map_of_yojson] reports a [severity_map_error], which it
   cannot, so this wrapper maps it to its message. *)
type exit_code_severities = Alert.severity_map

let exit_code_severities_of_yojson json =
  Alert.severity_map_of_yojson json
  |> Result.map_error Alert.severity_map_error_to_string

let exit_code_severities_to_yojson = Alert.severity_map_to_yojson

(* A cron job's fields, with the schedule's type left open. A field's decoder
   sees only its own field, so a schedule refused by one could not say which
   job it belongs to, and a manifest can declare several. The derived decoder
   therefore keeps the schedule as the JSON it was written as, and
   [cron_job_of_yojson] reads it once the job's name is in hand. *)
type 'schedule cron_job_fields = {
  name : string;
  image : cron_image;
  schedule : 'schedule;
  network : string option; [@default None]
  env_vars : string_map option; [@default None]
  (* Written to a mode-600 file on the box instead of into the crontab line.
     See lib/server/cron_secrets.ml for why the distinction exists. *)
  secret_env_vars : string_map option; [@default None]
  registry_user : string option; [@default None]
  registry_pass : string option; [@default None]
  alert_sinks : Alert.sinks option; [@default None]
  exit_code_severities : exit_code_severities option; [@default None]
  server : server;
}
[@@deriving yojson]

type cron_job = Bondi_common.Cron_schedule.t cron_job_fields

let cron_job_to_yojson =
  cron_job_fields_to_yojson Bondi_common.Cron_schedule.to_yojson

(* The schedule is written into root's crontab on the box, so one outside the
   grammar is refused here, before any server is contacted, naming the job and
   echoing what was written, as the image refusals above echo theirs: the
   message reaches only the terminal of the operator who wrote it. [%S] prints a
   newline as [\n], so the probe that would have started a second crontab line
   is shown as the one line it was written on. *)
let cron_schedule_of_yojson ~job json =
  Bondi_common.Cron_schedule.of_yojson json
  |> Result.map_error (fun e ->
      Printf.sprintf "cron job %S schedule %s: %s" job
        (Yojson.Safe.to_string json)
        (Bondi_common.Cron_schedule.json_error_to_string e))

let cron_job_of_yojson json : (cron_job, string) result =
  let ( let* ) = Result.bind in
  let* (fields : Yojson.Safe.t cron_job_fields) =
    cron_job_fields_of_yojson (fun schedule -> Ok schedule) json
  in
  let* schedule = cron_schedule_of_yojson ~job:fields.name fields.schedule in
  Ok { fields with schedule }

(* The retry limit is refined once, at decode, so a [Max_backoff_retries.t]
   is the only thing that ever leaves this module and the refusal can name the
   field as the manifest spells it. Any JSON value that is not an integer
   (a string, a float, a bool, null inside a list) is refused with the same
   words, so the operator is told what to write, not what the decoder saw.

   A negative limit is refused because Alloy would take it and, [assumed from
   Alloy v1.8.0's loki.write source], send once and never retry, with no
   complaint. *)
type max_backoff_retries = Bondi_common.Alloy_river.Max_backoff_retries.t

let max_backoff_retries_to_yojson limit : Yojson.Safe.t =
  `Int (Bondi_common.Alloy_river.Max_backoff_retries.to_int limit)

let max_backoff_retries_of_yojson (json : Yojson.Safe.t) :
    (max_backoff_retries, string) result =
  let field = "alloy.grafana_cloud.max_backoff_retries: " in
  match json with
  | `Int n -> (
      match Bondi_common.Alloy_river.Max_backoff_retries.of_int n with
      | Ok limit -> Ok limit
      | Error reason -> Error (field ^ reason))
  | `Null
  | `Bool _
  | `Intlit _
  | `Float _
  | `String _
  | `Assoc _
  | `List _ ->
      Error (field ^ "expected a whole number")

type alloy_grafana_cloud = {
  instance_id : string;
  api_key : string;
  endpoint : string;
  max_backoff_retries : max_backoff_retries option; [@default None]
}
[@@deriving yojson]

type alloy = {
  image : alloy_image option; [@default None]
  grafana_cloud : alloy_grafana_cloud;
  collect : string option; [@default None]
  labels : string_map option; [@default None]
}
[@@deriving yojson]

type managed_container = {
  name : string;
  image : string; (* Base image without tag *)
  tag : string;
  restart : string;
  network : string option; [@default None]
  ports : string list option; [@default None]
  env_vars : string_map option; [@default None]
  secret_env_vars : string_map option; [@default None]
}
[@@deriving yojson]

type t = {
  user_service : user_service option; [@key "service"] [@default None]
  bondi_server : bondi_server; [@key "bondi_server"]
  traefik : traefik option; [@key "traefik"] [@default None]
  cron_jobs : cron_job list option; [@key "cron_jobs"] [@default None]
  alloy : alloy option; [@key "alloy"] [@default None]
  managed_containers : managed_container list option;
      [@key "managed_containers"] [@default None]
}
[@@deriving yojson]

module Managed_container = Bondi_common.Managed_container

(* Plain and secret values become one env list distinguished by constructor;
   a key declared in both maps is rejected by [Managed_container.create]. *)
let env_of_managed_container entry =
  let tagged constructor = function
    | None -> []
    | Some vars -> List.map (fun (key, value) -> (key, constructor value)) vars
  in
  tagged (fun value -> Managed_container.Plain value) entry.env_vars
  @ tagged (fun value -> Managed_container.Secret value) entry.secret_env_vars

let spec_of_managed_container entry =
  let ( let* ) = Result.bind in
  let* restart = Managed_container.restart_policy_of_string entry.restart in
  let* ports =
    Managed_container.ports_of_strings (Option.value entry.ports ~default:[])
  in
  Managed_container.create ~name:entry.name ~image:entry.image ~tag:entry.tag
    ~restart ~network:entry.network ~ports
    ~env:(env_of_managed_container entry)

let managed_containers config =
  let ( let* ) = Result.bind in
  let collect acc entry =
    let* specs = acc in
    let* spec = spec_of_managed_container entry in
    Ok (spec :: specs)
  in
  List.fold_left collect (Ok [])
    (Option.value config.managed_containers ~default:[])
  |> Result.map List.rev
  |> Result.map_error Managed_container.error_to_string

(* Returns all servers: from user_service and from each cron job's server. Deduplicated by ip_address. *)
let servers config =
  let from_service =
    match config.user_service with
    | Some s -> s.servers
    | None -> []
  in
  let from_cron =
    match config.cron_jobs with
    | Some jobs -> List.map (fun j -> j.server) jobs
    | None -> []
  in
  let all = from_service @ from_cron in
  (* Dedupe by ip_address, preserving order (first occurrence wins) *)
  let seen = ref [] in
  List.filter
    (fun s ->
      if List.mem s.ip_address !seen then false
      else (
        seen := s.ip_address :: !seen;
        true))
    all

(* The one test of whether a job is this box's. [declared_for_server] answers
   names with it and [Deploy.cron_jobs_for_server] filters records with it, and the
   second keeps the predicate rather than matching on the first's names: two
   servers may each declare a job of the same name, and a name list would hand
   one box the other's. *)
let is_declared_for ~ip_address (j : cron_job) =
  String.equal j.server.ip_address ip_address

let declared_for_server ~ip_address cron_jobs =
  match cron_jobs with
  | None -> []
  | Some jobs ->
      List.filter_map
        (fun (j : cron_job) ->
          match is_declared_for ~ip_address j with
          | true -> Some j.name
          | false -> None)
        jobs

let config_file_name = "bondi.yaml"

let read_file path =
  try
    let ic = open_in path in
    let length = in_channel_length ic in
    let contents = really_input_string ic length in
    close_in ic;
    Ok contents
  with
  (* The two the reads raise; an [Out_of_memory] is not a config error. *)
  | (Sys_error _ | End_of_file) as exn -> Error (Printexc.to_string exn)

let env_map () =
  let entries = Unix.environment () |> Array.to_list in
  let parse_entry entry =
    match String.split_on_char '=' entry with
    | [] -> None
    | key :: rest -> Some (key, String.concat "=" rest)
  in
  List.filter_map parse_entry entries

let rec yojson_of_yaml = function
  | `O assoc ->
      `Assoc (List.map (fun (key, value) -> (key, yojson_of_yaml value)) assoc)
  | `A list -> `List (List.map yojson_of_yaml list)
  | `String value -> `String value
  | `Float value ->
      (* YAML does not distinguish int from float; coerce whole numbers *)
      let truncated = Float.trunc value in
      if Float.equal truncated value then `Int (int_of_float value)
      else `Float value
  | `Bool value -> `Bool value
  | `Null -> `Null

let ensure_optional_key key (json : Yojson.Safe.t) : Yojson.Safe.t =
  match json with
  | `Assoc assoc ->
      let has_key = List.exists (fun (k, _) -> k = key) assoc in
      if has_key then `Assoc assoc else `Assoc (assoc @ [ (key, `Null) ])
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as
    other ->
      other

let ensure_cron_jobs_key = ensure_optional_key "cron_jobs"
let ensure_service_key = ensure_optional_key "service"
let ensure_traefik_key = ensure_optional_key "traefik"
let ensure_alloy_key = ensure_optional_key "alloy"
let ensure_managed_containers_key = ensure_optional_key "managed_containers"

(* With [traefik:] the service's port is the one its router sends traffic to,
   so a service without one could be deployed and never answer its domain. The
   decode reads the field as optional, which it is without a proxy, and this
   pass restores the requirement where it holds, naming the field. A manifest
   with [traefik:] and no service routes nothing and needs no port. *)
let validate_service_port config =
  match (config.traefik, config.user_service) with
  | Some _, Some { port = None; _ } ->
      Error
        "invalid bondi.yaml: service.port is required when traefik: is \
         declared: it is the port Traefik routes the domain to"
  | Some _, Some { port = Some _; _ }
  | Some _, None
  | None, Some _
  | None, None ->
      Ok config

let validate_alloy_collect config =
  match config.alloy with
  | None -> Ok config
  | Some alloy -> (
      match alloy.collect with
      | None -> Ok config
      | Some s -> (
          match Bondi_common.Alloy_river.collect_mode_of_string s with
          | Ok _ -> Ok config
          | Error msg -> Error msg))

(* The credentials reach the host as a [KEY=VALUE] environment file, and
   [docker run --env-file] reads one record per line with no quoting or
   escaping syntax. A control character in a value is therefore not data: a
   newline ends the record and whatever follows declares a variable nobody
   wrote. The values are rejected here, where the configuration is read, rather
   than escaped where the file is rendered -- there is no escape --env-file
   would decode -- so every later reader of an [alloy] block holds values it
   can write verbatim. The message names the variable and never the value,
   which is a credential.

   An [=] inside a value is left alone: --env-file takes everything after the
   first [=] to the end of the line as the value, so an [=] beyond it reshapes
   nothing. *)
let validate_alloy_credentials config =
  match config.alloy with
  | None -> Ok config
  | Some alloy -> (
      let offending =
        List.find_opt
          (fun (_, value) -> Bondi_common.String_utils.has_control_char value)
          [
            ("GRAFANA_CLOUD_INSTANCE_ID", alloy.grafana_cloud.instance_id);
            ("GRAFANA_CLOUD_API_KEY", alloy.grafana_cloud.api_key);
          ]
      in
      match offending with
      | None -> Ok config
      | Some (variable, _) ->
          Error
            (Printf.sprintf
               "invalid Grafana Cloud credential for %s: values may not \
                contain control characters"
               variable))

(* A cron job runs in a container named after it, in the one namespace every
   other container on the box shares, and its run removes the container that
   holds its name when it cleans up. A job named like the service, its
   blue-green candidate, a built-in container, a managed container or another
   job is refused here, by [Cron_job_name], the rule the orchestrator applies to
   the payload as well. The whole manifest is checked rather than each server's
   share of it: stricter, and the estate shares no name across servers. Every
   clash is named, so one edit fixes them all. *)
let validate_cron_job_names config =
  let jobs = Option.value config.cron_jobs ~default:[] in
  let service =
    Option.map
      (fun (service : user_service) -> service.name)
      config.user_service
  in
  let managed =
    List.map
      (fun (entry : managed_container) ->
        Bondi_common.Managed_container.container_name_of entry.name)
      (Option.value config.managed_containers ~default:[])
  in
  let names = List.map (fun (job : cron_job) -> job.name) jobs in
  match Bondi_common.Cron_job_name.unsafe_path_refusal names with
  | Some message -> Error message
  | None -> (
      match
        Bondi_common.Cron_job_name.refusal
          (Bondi_common.Cron_job_name.collisions ~service ~managed names)
      with
      | None -> Ok config
      | Some message -> Error message)

(* A job's secrets are written to the box as one [KEY=VALUE] per line and read
   back with no unquoting, so a control character in either half is a second
   entry rather than data: a value holding a newline loses its tail to a
   variable nobody wrote. [Env_entry] is the rule managed containers' entries
   follow and the orchestrator applies again. The message names the job and the
   key and never the value, which is a credential. *)
let validate_cron_secrets config =
  let jobs =
    List.map
      (fun (job : cron_job) ->
        (job.name, Option.value job.secret_env_vars ~default:[]))
      (Option.value config.cron_jobs ~default:[])
  in
  match Bondi_common.Env_entry.job_refusal jobs with
  | None -> Ok config
  | Some message -> Error message

(* An encrypted private key with nothing to unlock it cannot sign, and the key
   file states its own cipher in cleartext, so the configuration is refused
   where it is read rather than at the connection. Left to the connection, ssh
   offers the key -- an OpenSSH key file carries its public half in cleartext --
   the host accepts it, and the signature that never comes is reported by the
   host as an authorization failure: someone else's verdict on a fault that is
   entirely local, which is the thing this refusal exists to stop.

   The rule [validate_alloy_credentials] states holds here too: the message
   names the fields and never their values, one of which is a credential.

   The walk is over [servers], which is the deduplicated list: a cron job whose
   server block repeats an [ip_address] already seen is dropped there, so an
   [ssh] block that differs from the one the first occurrence carried is never
   classified here. What that costs is the early report, not the refusal --
   [Remote_exec] asks [Private_key.identity] again for the server it is about to
   open a session to, and refuses in the same sentence before anything is staged
   or dialled.

   The first refusal ends the read. A file that cannot authenticate to one
   server is a file to fix, not a run to begin, and repeating the same refusal
   once per host says nothing the first one did not. *)
let validate_ssh_identity config =
  let refusal server =
    match server.ssh with
    | None -> None
    | Some ssh -> (
        match
          Private_key.identity ~contents:ssh.private_key_contents
            ~passphrase:ssh.private_key_pass
        with
        | Private_key.Ambient
        | Private_key.Staged_key
        | Private_key.Own_agent _ ->
            None
        | Private_key.Refused { reason } ->
            Some (Private_key.refusal_message ~server:server.ip_address ~reason)
        )
  in
  match List.find_map refusal (servers config) with
  | None -> Ok config
  | Some message -> Error message

(* The library's own resolution of a positioned tree's scalars, into the JSON
   the record decoders read. A refusal here is the library's message, as it was
   when the text was read with [Yaml.of_string]. *)
let json_of_node node =
  Yaml.to_json (Manifest_yaml.to_yaml node)
  |> Result.map yojson_of_yaml
  |> Result.map_error (fun (`Msg message) -> message)

(* The document as written, as far as the retired-key scan reads it: the keys
   and the shape under them, and nothing of the values. It is built from the
   positioned tree, which exists for every manifest that parses, rather than
   from the library's JSON, which refuses an unquoted placeholder (a mapping
   keyed by a mapping). A key that is not a scalar is left out: the scan looks
   for names, and such a key names nothing. *)
let rec shape_of_node (node : Manifest_yaml.node) : Yojson.Safe.t =
  match node with
  | Scalar { text; _ } -> `String text
  | Sequence { items; _ } -> `List (List.map shape_of_node items)
  | Mapping { entries; _ } ->
      `Assoc
        (List.filter_map
           (fun ((key : Manifest_yaml.node), value) ->
             match key with
             | Scalar { text; _ } -> Some (text, shape_of_node value)
             | Sequence _
             | Mapping _ ->
                 None)
           entries)

(* The position of the first key that is not a scalar, in document order. *)
let rec first_non_scalar_key (node : Manifest_yaml.node) =
  match node with
  | Scalar _ -> None
  | Sequence { items; _ } -> List.find_map first_non_scalar_key items
  | Mapping { entries; _ } ->
      List.find_map
        (fun ((key : Manifest_yaml.node), value) ->
          match key with
          | Sequence { at; _ }
          | Mapping { at; _ } ->
              Some at
          | Scalar _ -> first_non_scalar_key value)
        entries

(* The read with its two impure inputs passed in: the file's text and the
   environment the placeholders are filled from. Nothing here touches the
   filesystem or the process environment, so a test drives it with plain data.

   The text is parsed before anything is filled in, so a value is never read
   as YAML. A retired key is refused next, on the tree as written and before
   anything else is checked, so it is named whatever else is wrong with the
   file: an unquoted placeholder on a retired key would otherwise be refused as
   a field taking a literal, and the line rewritten only to be refused again.
   Neither refusal asks for a variable, so the operator is not told to export
   one for a line they must change or delete. Then the placeholders are checked
   for where they sit and filled in, which is [Manifest_template.fill]'s
   business. *)
let of_text ~(env : (string * string) list) text =
  let ( let* ) = Result.bind in
  let refused error = Template_error.message error in
  let* node =
    Manifest_yaml.parse text
    |> Result.map_error (fun parse_error ->
        refused (Template_error.Yaml_parse parse_error))
  in
  let* () = Retired_fields.check (shape_of_node node) in
  let* filled =
    Manifest_template.fill ~lookup:(fun name -> List.assoc_opt name env) node
    |> Result.map_error refused
  in
  let* json =
    json_of_node filled
    |> Result.map_error (fun message ->
        (* Reached by a key that is not a scalar and holds no placeholder,
           which the shape check leaves alone. The library gives no place. *)
        match first_non_scalar_key filled with
        | Some { line; column } ->
            Printf.sprintf "line %d, column %d: %s" line column message
        | None -> message)
  in
  let json =
    json
    |> ensure_cron_jobs_key
    |> ensure_service_key
    |> ensure_traefik_key
    |> ensure_alloy_key
    |> ensure_managed_containers_key
  in
  let* config =
    of_yojson json |> Result.map_error (fun msg -> "invalid bondi.yaml: " ^ msg)
  in
  let* config = validate_service_port config in
  let* config = validate_alloy_collect config in
  let* config = validate_alloy_credentials config in
  let* config = validate_cron_job_names config in
  let* config = validate_cron_secrets config in
  let* config = validate_ssh_identity config in
  let* _ = managed_containers config in
  Ok config

let read () =
  Result.bind (read_file config_file_name) (of_text ~env:(env_map ()))
