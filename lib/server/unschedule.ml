module Unschedule_document = Bondi_common.Unschedule_document

let ( let* ) = Result.bind

let decode body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error msg ->
      Error (Handler_error.Invalid_request ("invalid JSON: " ^ msg))
  | json ->
      Unschedule_document.request_of_yojson json
      |> Result.map_error (fun msg ->
          Handler_error.Invalid_request ("invalid unschedule request: " ^ msg))

(* Every name is checked before the first read. A name is quoted as it was
   sent, and no path is built from it, so the refusal points at nothing on the
   box. *)
let check_names names =
  match Bondi_common.Cron_job_name.unsafe_path_statement names with
  | None -> Ok ()
  | Some statement ->
      Error
        (Handler_error.Invalid_request
           ("unschedule refused, so nothing was removed: " ^ statement))

(* Every name's files are attempted before any failure is reported, so one
   directory holding something Bondi did not write does not leave another
   job's secrets behind. *)
let remove_files ~payload_root names =
  List.map
    (fun name -> (name, Cron_secrets.remove_job_files ~root:payload_root name))
    names

(* Each job's answer, or every reason a job's files would not go. *)
let split outcomes =
  List.partition_map
    (fun (job, outcome) ->
      match outcome with
      | Ok files_removed -> Either.Left (job, files_removed)
      | Error msg -> Either.Right msg)
    outcomes

let files_refusal ~lines_removed messages =
  Handler_error.Orchestrator_failure
    (Printf.sprintf
       "unschedule removed the crontab entries of %s, and could not remove \
        every job's files: %s"
       (match lines_removed with
       | [] -> "no job"
       | _ :: _ -> String.concat ", " lines_removed)
       (String.concat "; " messages))

let unschedule ~crontab_path ~spool_dir ~payload_root body =
  let* { Unschedule_document.jobs } = decode body in
  let* () = check_names jobs in
  let* lines_removed =
    Crontab.remove_entries ~crontab_path ~spool_dir jobs
    |> Result.map_error (fun msg -> Handler_error.Orchestrator_failure msg)
  in
  match split (remove_files ~payload_root jobs) with
  | _, (_ :: _ as messages) -> Error (files_refusal ~lines_removed messages)
  | answered, [] ->
      Ok
        {
          Unschedule_document.removed =
            List.map
              (fun (job, files_removed) ->
                {
                  Unschedule_document.job;
                  line_removed = List.mem job lines_removed;
                  files_removed;
                })
              answered;
        }
