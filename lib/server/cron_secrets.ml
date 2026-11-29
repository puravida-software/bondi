(* The root and both file paths are Bondi_common.Cron_exec_line's, because the
   crontab line the server writes names the run file and the client reads the
   name back out of that same path. A second spelling of either here is a
   spelling that can drift from the line.

   The environment file's path is there for the second reason: the client checks
   that a job's files survived a rebuilt container, and it cannot look for a
   file whose name is written only in this library.

   The mode comes from the same place, because the client creates this directory
   too -- on the host, ahead of copying the files out of a container it is about
   to remove -- and a second spelling of 0700 is a second spelling that can
   drift. *)
let root = Bondi_common.Cron_exec_line.cron_root
let root_mode = Bondi_common.Cron_exec_line.cron_root_mode
let dir_of name = Filename.concat root name
let env_file_of = Bondi_common.Cron_exec_line.env_file_of
let run_file_of = Bondi_common.Cron_exec_line.run_file_of

(* Managed_container's rule, called rather than restated: this name arrives in a
   deploy payload from the network and is interpolated into a path that gets
   written, so a leading dot or any separator must not be representable, or
   "job" could name its way out of its own directory. Restating it gave two
   predicates that agreed and were held together by nothing. *)
let is_valid_name = Bondi_common.Cron_job_name.is_safe_path_name

let file_contents entries =
  String.concat ""
    (List.map (fun (k, v) -> Printf.sprintf "%s=%s\n" k v) entries)

let parse_file contents =
  contents
  |> String.split_on_char '\n'
  |> List.filter_map (fun line ->
      match String.index_opt line '=' with
      | None -> None
      | Some i ->
          let key = String.sub line 0 i in
          let value = String.sub line (i + 1) (String.length line - i - 1) in
          if key = "" then None else Some (key, value))

let merge ~plain ~secret =
  let overridden = List.map fst secret in
  let kept = List.filter (fun (k, _) -> not (List.mem k overridden)) plain in
  List.map (fun (k, v) -> Printf.sprintf "%s=%s" k v) (kept @ secret)

let rec mkdir_p path =
  if path = "/" || path = "." || Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path root_mode with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

(* 0o600 at creation. A chmod after the fact leaves a window in which the
   contents are world-readable, and O_TRUNC means a withdrawn secret does not
   survive in the tail of the old file. *)
let write_600 path contents =
  let fd =
    Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
  in
  Fun.protect
    ~finally:(fun () ->
      try Unix.close fd with
      | Unix.Unix_error _ -> ())
    (fun () ->
      let n = Unix.write_substring fd contents 0 (String.length contents) in
      if n <> String.length contents then
        failwith (Printf.sprintf "short write to %s" path));
  (* An existing file created before this ran, or by an older Bondi, keeps its
     old mode through O_CREAT. Set it explicitly. *)
  Unix.chmod path 0o600

(* The name check runs before any I/O, so a name that could escape the job's
   directory never reaches mkdir or open. No error message names the contents:
   for both files the contents are the thing the file exists to keep out of the
   crontab, and this text is returned to whoever ran the subcommand and mailed
   by cron. *)
let unsafe_name name =
  Printf.sprintf "unsafe cron job name for a config path: %S" name

let write_job_file ~name ~path_of contents =
  if not (is_valid_name name) then Error (unsafe_name name)
  else
    try
      mkdir_p (dir_of name);
      write_600 (path_of name) contents;
      Ok ()
    with
    | Unix.Unix_error (e, _, _) ->
        Error
          (Printf.sprintf "could not write %s: %s" (path_of name)
             (Unix.error_message e))
    | Failure msg -> Error msg

let write_env_file ~name entries =
  write_job_file ~name ~path_of:env_file_of (file_contents entries)

let write_run_file ~name payload =
  write_job_file ~name ~path_of:run_file_of (Yojson.Safe.to_string payload)

type env_file = Present of (string * string) list | Absent

(* A job's file under a root the caller names. The file's own name is the one
   Cron_exec_line spells, so the file read or removed under a test's root and
   the file the line's directory holds in production are named alike. *)
let file_under ~root ~path_of name =
  Filename.concat (Filename.concat root name) (Filename.basename (path_of name))

let env_file_under ~root name = file_under ~root ~path_of:env_file_of name

(* Missing is ENOENT at the open and nothing else: a directory that is gone
   takes the file with it, and that is a removed job. Every other way of not
   reading the file is an error, because a run that took it as missing or as
   empty would start without its secrets. The message names the path and the
   condition, never what was read. *)
let read_env_file ~root name =
  if not (is_valid_name name) then Error (unsafe_name name)
  else
    let path = env_file_under ~root name in
    let unread reason =
      Error (Printf.sprintf "could not read %s: %s" path reason)
    in
    match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Absent
    | exception Unix.Unix_error (e, _, _) -> unread (Unix.error_message e)
    | fd -> (
        (* A directory at the path opens, and is refused here: the channel
           will not wrap one. The descriptor is then closed by hand, as no
           channel owns it. *)
        match Unix.in_channel_of_descr fd with
        | exception Unix.Unix_error (e, _, _) ->
            (try Unix.close fd with
            | Unix.Unix_error _ -> ());
            unread (Unix.error_message e)
        | ic -> (
            (* Read to the end rather than to a length asked for first, so the
               read never trusts a size the path reports. *)
            match
              Fun.protect
                ~finally:(fun () -> close_in_noerr ic)
                (fun () -> In_channel.input_all ic)
            with
            | contents -> Ok (Present (parse_file contents))
            | exception Sys_error reason -> unread reason))

(* Whether [remove] found something at [path]: [false] for a path already gone,
   which is the answer for a job that was never there. *)
let removed_at remove path =
  match remove path with
  | () -> Ok true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (e, _, _) ->
      Error
        (Printf.sprintf "could not remove %s: %s" path (Unix.error_message e))

(* The run file goes first: a fire that has not yet opened it then finds no job,
   and one that has finds no env file and is refused by the run. The directory
   is removed with rmdir and not emptied, so anything in it Bondi did not write
   stays, and the removal says so. *)
let remove_job_files ~root name =
  if not (is_valid_name name) then Error (unsafe_name name)
  else
    let ( let* ) = Result.bind in
    let* run =
      removed_at Unix.unlink (file_under ~root ~path_of:run_file_of name)
    in
    let* env = removed_at Unix.unlink (env_file_under ~root name) in
    let* dir = removed_at Unix.rmdir (Filename.concat root name) in
    Ok (run || env || dir)
