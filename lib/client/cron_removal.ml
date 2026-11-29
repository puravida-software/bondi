type files = Both | Run_only | Env_only | No_files
type candidate = { job : string; files : files }

type not_checked =
  | Crontab_malformed of Crontab_listing.malformation
  | Crontab_unreadable of string
  | Payloads_unread of {
      message : string;
      jobs : string list;
      unnamed : int list;
    }
  | Orchestrator_too_old of {
      refusal : string;
      jobs : string list;
      unnamed : int list;
    }

type verdict =
  | Nothing_to_remove of { unnamed : int list }
  | Remove of { candidates : candidate list; unnamed : int list }
  | Not_checked of not_checked

(* The section as two facts: the names its entries read, and the positions of
   the entries nobody could name. [No_section] is a file read whole that holds
   no Bondi line, so it is the empty section and not a refusal. *)
let entries_of crontab =
  match crontab with
  | Crontab_listing.Malformed malformation ->
      Error (Crontab_malformed malformation)
  | Crontab_listing.Unreadable message -> Error (Crontab_unreadable message)
  | Crontab_listing.No_section -> Ok ([], [])
  | Crontab_listing.Section { entries } ->
      let named, unnamed =
        List.partition_map
          (fun entry ->
            match entry with
            | Crontab_listing.Named job
            | Crontab_listing.Legacy { position = _; job } ->
                Left job
            | Crontab_listing.Unnamed { position } -> Right position)
          entries
      in
      Ok (named, unnamed)

(* The section's names the manifest does not declare, in the section's order,
   each once: two entries naming one job are one job to remove, and the box's
   [unschedule] takes every entry naming it. *)
let undeclared ~declared named =
  List.fold_left
    (fun acc job ->
      match
        List.exists (String.equal job) declared
        || List.exists (String.equal job) acc
      with
      | true -> acc
      | false -> job :: acc)
    [] named
  |> List.rev

(* The paths are compared whole, as [Cron_payload] compares them, so a stray
   file elsewhere under the directory cannot stand in for a job's own. *)
let files_of ~files job =
  let holds path = List.exists (String.equal path) files in
  match
    ( holds (Bondi_common.Cron_exec_line.run_file_of job),
      holds (Bondi_common.Cron_exec_line.env_file_of job) )
  with
  | true, true -> Both
  | true, false -> Run_only
  | false, true -> Env_only
  | false, false -> No_files

let files_listed payloads =
  match payloads with
  | Cron_payload.Unlisted message -> Error message
  | Cron_payload.Root_absent -> Ok []
  | Cron_payload.Payloads { files } -> Ok files

let verdict ~declared ~wanted_version ~crontab ~payloads =
  match entries_of crontab with
  | Error not_checked -> Not_checked not_checked
  | Ok (named, unnamed) -> (
      let jobs = undeclared ~declared named in
      match (files_listed payloads, jobs) with
      | Error message, _ ->
          Not_checked (Payloads_unread { message; jobs; unnamed })
      | Ok _, [] -> Nothing_to_remove { unnamed }
      | Ok files, _ :: _ -> (
          match Server_version.removes_cron_jobs wanted_version with
          | Error refusal ->
              Not_checked (Orchestrator_too_old { refusal; jobs; unnamed })
          | Ok () ->
              Remove
                {
                  candidates =
                    List.map
                      (fun job -> { job; files = files_of ~files job })
                      jobs;
                  unnamed;
                }))

let to_ask = function
  | Remove { candidates; unnamed = _ } -> Some candidates
  | Nothing_to_remove _
  | Not_checked _ ->
      None

let question = "remove them? [y/N] "

(* A list as an operator reads it. Written from a first and a rest so there is
   no empty case to word. *)
let rec phrase first rest =
  match rest with
  | [] -> first
  | [ last ] -> Printf.sprintf "%s and %s" first last
  | next :: more -> Printf.sprintf "%s, %s" first (phrase next more)

let jobs_phrase jobs =
  match jobs with
  | [] -> "no cron job"
  | [ job ] -> "cron job " ^ job
  | first :: rest -> "cron jobs " ^ phrase first rest

let candidate_line { job; files } =
  match files with
  | Both -> Printf.sprintf "  %s, with its run and secrets files" job
  | Run_only ->
      Printf.sprintf
        "  %s, with its run file (it has no secrets file on the box)" job
  | Env_only ->
      Printf.sprintf
        "  %s, with its secrets file (it has no run file on the box)" job
  | No_files ->
      Printf.sprintf
        "  %s (its run and secrets files are already gone from the box)" job

let unnamed_lines ~server unnamed =
  match unnamed with
  | [] -> []
  | [ position ] ->
      [
        Printf.sprintf
          "entry %d of the Bondi crontab section on server %s could not be \
           read as a job, so it is kept"
          position server;
      ]
  | first :: rest ->
      [
        Printf.sprintf
          "entries %s of the Bondi crontab section on server %s could not be \
           read as jobs, so they are kept"
          (phrase (string_of_int first) (List.map string_of_int rest))
          server;
      ]

let malformation_phrase malformation =
  match malformation with
  | Crontab_listing.End_without_begin ->
      "a Bondi crontab section closes that was never opened"
  | Crontab_listing.Begin_without_end ->
      "a Bondi crontab section opens and the file ends inside it"
  | Crontab_listing.Nested_begin ->
      "a Bondi crontab section opens inside one already open"

let nothing_removed ~server jobs =
  match jobs with
  | [] -> Printf.sprintf "nothing was removed from server %s" server
  | _ :: _ ->
      Printf.sprintf
        "nothing was removed from server %s, where bondi.yaml no longer \
         declares %s"
        server (jobs_phrase jobs)

(* The transports' accounts are printed on one line, as the status table prints
   them: each is the transport's own words about its failure, and neither
   source hands this module a line of the file. *)
let not_checked_line ~server not_checked =
  let single_line = Bondi_common.String_utils.single_line in
  match not_checked with
  | Crontab_malformed malformation ->
      Printf.sprintf
        "%s: which cron jobs it fires could not be read, because %s"
        (nothing_removed ~server [])
        (malformation_phrase malformation)
  | Crontab_unreadable message ->
      Printf.sprintf
        "%s: which cron jobs it fires could not be read, because its crontab \
         was not read: %s"
        (nothing_removed ~server [])
        (single_line message)
  | Payloads_unread { message; jobs; unnamed = _ } ->
      Printf.sprintf
        "%s: the directory its cron jobs keep their files in was not listed, \
         so what a removal there takes is unknown: %s"
        (nothing_removed ~server jobs)
        (single_line message)
  | Orchestrator_too_old { refusal; jobs; unnamed = _ } ->
      Printf.sprintf "%s: %s" (nothing_removed ~server jobs) refusal

let removal_list ~server verdict =
  match verdict with
  | Nothing_to_remove { unnamed } -> unnamed_lines ~server unnamed
  | Remove { candidates; unnamed } ->
      Printf.sprintf
        "server %s fires cron jobs bondi.yaml no longer declares for it; \
         removing one takes its crontab line off the box, then its files:"
        server
      :: List.map candidate_line candidates
      @ unnamed_lines ~server unnamed
  | Not_checked
      ((Payloads_unread { unnamed; _ } | Orchestrator_too_old { unnamed; _ }) as
       not_checked) ->
      not_checked_line ~server not_checked :: unnamed_lines ~server unnamed
  | Not_checked ((Crontab_malformed _ | Crontab_unreadable _) as not_checked) ->
      [ not_checked_line ~server not_checked ]

let names candidates = List.map (fun { job; _ } -> job) candidates

let declined_line ~server candidates =
  Printf.sprintf "removal declined, so server %s keeps %s firing" server
    (jobs_phrase (names candidates))

let no_terminal_line ~server candidates =
  Printf.sprintf
    "no terminal to ask at, so nothing was removed from server %s; run at a \
     terminal, setup would remove %s"
    server
    (jobs_phrase (names candidates))

let unschedule_command =
  Printf.sprintf "exec -i %s bondi-server unschedule"
    Bondi_common.Builtin_container.orchestrator

let unschedule_request jobs =
  Bondi_common.Unschedule_document.request_to_yojson { jobs }
  |> Yojson.Safe.to_string

let answer_excerpt output =
  Bondi_common.String_utils.single_line output
  |> Bondi_common.String_utils.bounded ~limit:200
  |> Printf.sprintf "%S"

(* The change a job's answer stands for: what the box did, by the two facts it
   reports. A job it found neither a line nor files for is no change. *)
let change_of_removed
    ({ job; line_removed; files_removed } :
      Bondi_common.Unschedule_document.removed) =
  match (line_removed, files_removed) with
  | true, true -> Some (Setup_changes.Cron_job_removed job)
  | true, false -> Some (Setup_changes.Cron_job_line_removed job)
  | false, true -> Some (Setup_changes.Cron_job_files_removed job)
  | false, false -> None

(* The box's answer is read for what it says it did, and only for the jobs the
   request named: a name the answer adds is not one anybody confirmed, and is
   never put in front of the operator. The refusals quote the output cut to one
   short line -- the answer's schema holds names and booleans, so a payload that
   is not one is the box saying something else, and what it said is the
   diagnosis. The strict decoder's own reason names only the keys it found. *)
let removed_of_answer ~requested output =
  match Yojson.Safe.from_string output with
  | exception Yojson.Json_error _ ->
      Error
        (Printf.sprintf
           "the orchestrator's answer to the removal was not JSON: %s"
           (answer_excerpt output))
  | json -> (
      match Bondi_common.Unschedule_document.answer_of_yojson json with
      | Error reason ->
          Error
            (Printf.sprintf
               "the orchestrator's answer to the removal was not one: %s (it \
                read: %s)"
               reason (answer_excerpt output))
      | Ok { removed } ->
          Ok
            (List.filter_map
               (fun (entry : Bondi_common.Unschedule_document.removed) ->
                 match List.exists (String.equal entry.job) requested with
                 | true -> change_of_removed entry
                 | false -> None)
               removed))
