(* Crontab management for Bondi cron jobs.
   Writes to root's crontab at /var/spool/cron/crontabs/root.
   A generated line carries a schedule, a command and a path; the job itself
   sits in the file that path names. The curl shape it replaced is read but
   never written, and the reader for it is Bondi_common.Cron_legacy_line. *)

open Json_helpers
module Alert = Bondi_common.Alert

let ( let* ) = Result.bind

type scheduled_job = { name : string; image : string } [@@deriving eq, show]
(** A cron job found in the system crontab. *)

(** A Bondi line as the reader could resolve it. *)
type listed_job = Job of scheduled_job | Unreadable of { position : int }
[@@deriving eq, show]

let crontab_path = "/var/spool/cron/crontabs/root"
let crontab_spool_dir = "/var/spool/cron/crontabs"
let bondi_begin_marker = Bondi_common.Cron_section.begin_marker
let bondi_end_marker = Bondi_common.Cron_section.end_marker

(* Run payload written to the run subcommand's standard input *)
type run_payload = {
  job : string;
  image : string;
  network : string option; [@default None]
  env_vars : string_map option; [@default None]
  alert_sinks : Alert.sinks option; [@default None]
  exit_code_severities : Strategy.Simple.exit_code_severities option;
      [@default None]
}
[@@deriving yojson]

(* Serialised through the deriving encoder rather than assembled by hand, so
   this and Run's decoder are one record and a field added to either without the
   other fails to compile. secret_env_vars is absent from the payload type and
   therefore cannot be written into the file by accident: secrets keep their own
   file, written by Cron_secrets. *)
let run_payload_of_cron_job (c : Strategy.Simple.cron_job) : Yojson.Safe.t =
  run_payload_to_yojson
    {
      job = c.name;
      image = Bondi_common.Image_reference.to_string c.image;
      network = c.network;
      env_vars = c.env_vars;
      alert_sinks = c.alert_sinks;
      exit_code_severities = c.exit_code_severities;
    }

let read_crontab () : (string, string) result =
  try
    let ic = open_in crontab_path in
    let contents = really_input_string ic (in_channel_length ic) in
    close_in ic;
    Ok contents
  with
  | Sys_error _ -> Ok ""
  (* The one other exception the read raises: a file shorter than the length
     it reported. Anything else -- a cancellation, a runtime fault -- is not a
     crontab that could not be read, and is left to propagate. *)
  | End_of_file as exn -> Error (Printexc.to_string exn)

(* The legacy [curl -d '<json>'] line's readers are
   Bondi_common.Cron_legacy_line's, not a second copy of them. The client reads
   a host's spool file with the same grammar, and one reader undoing the
   writer's quoting while the other did not is how the same line came to name a
   job on one side and nothing on the other.

   What stays here is the parse. That module hands back the shell's argument as
   the bytes curl would have been given, which are not required to be JSON at
   all; this module's callers want a value, so this is where the text becomes
   one and where a payload that does not parse becomes None. *)
let json_from_cron_line line =
  match Bondi_common.Cron_legacy_line.payload_of line with
  | None -> None
  | Some payload -> (
      match Yojson.Safe.from_string payload with
      | json -> Some json
      | exception Yojson.Json_error _ -> None)

let job_name_from_cron_line = Bondi_common.Cron_legacy_line.job_name_of
let image_from_cron_line = Bondi_common.Cron_legacy_line.image_of

(* The path in a generated line, recovered and then re-derived: the name is the
   directory the run file sits in, and the line is accepted only when
   run_file_of rebuilds the very string the line carried, so a hand-edited line
   naming ../../somewhere cannot be followed.

   Bondi_common.Cron_exec_line's, not a copy of it. The client reads a host's
   spool file with the same function and entry_of_cron_job below writes the
   marker that function looks for, so writer and both readers are one shape. *)
let job_name_from_exec_line = Bondi_common.Cron_exec_line.job_name_of
let string_of_lines lines = String.concat "\n" lines ^ "\n"

(* The redirection is evaluated inside the container, not by the host's shell,
   which is why the command is wrapped in sh -c. /etc/bondi/cron is the
   orchestrator's own view of the job's files; setup bind-mounts the host
   directory at the same path so a rebuilt container does not lose them, and the
   reader inside the container is the only side that has to be right about where
   they are.

   The job name is the only thing interpolated, and it arrives having already
   passed Cron_secrets.is_valid_name: the deploy writes the job's files before
   it writes its line, and that check refuses a name holding a quote, a slash or
   a leading dot. So there is nothing here to escape, and the path is taken from
   Cron_secrets so the line and the writer cannot name different files.

   The command and the redirection are not spelled here either: they are
   Bondi_common.Cron_exec_line's marker, which is the string both readers search
   for. A change to what this line runs is therefore a change every reader
   follows, rather than one that leaves them naming nothing.

   docker exec exits with the exec'd command's status, so a failing run is a
   non-zero line and cron mails it. That is what the curl flags used to buy. *)
let entry_of_cron_job (c : Strategy.Simple.cron_job) =
  Printf.sprintf "%s docker exec %s sh -c '%s%s'"
    (Bondi_common.Cron_schedule.to_string c.schedule)
    Bondi_common.Builtin_container.orchestrator
    Bondi_common.Cron_exec_line.exec_marker
    (Cron_secrets.run_file_of c.name)

let generate_bondi_entries cron_jobs =
  (bondi_begin_marker :: List.map entry_of_cron_job cron_jobs)
  @ [ bondi_end_marker ]

(* The orchestrator bind-mounts the spool DIRECTORY, so a rename inside it is a
   rename on the host's own spool and cron sees a whole file or the old one.
   The write goes to a temporary file in that directory, mode 600 from the
   moment it exists, and is renamed over the crontab: truncating in place left a
   window in which cron could read a half-written crontab, and a failed write
   left one behind. A failure removes the temporary file.

   Narrowed to what a write raises: [Sys_error] from the output or the close,
   and [Unix_error] from the open and the rename. A catch-all here would answer
   a cancellation or an [Out_of_memory] with "the crontab could not be
   written", and the process would carry on as if that were routine. *)
let write_crontab_at path contents : (unit, string) result =
  let temp =
    Filename.concat (Filename.dirname path)
      (Printf.sprintf ".%s.bondi-%d.tmp" (Filename.basename path)
         (Unix.getpid ()))
  in
  try
    let fd =
      Unix.openfile temp [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
    in
    let oc = Unix.out_channel_of_descr fd in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () ->
        output_string oc contents;
        flush oc);
    Unix.rename temp path;
    Ok ()
  with
  | (Sys_error _ | Fun.Finally_raised (Sys_error _)) as exn ->
      (try Unix.unlink temp with
      | Unix.Unix_error _ -> ());
      Error (Printexc.to_string exn)
  | Unix.Unix_error (e, _, _) ->
      (try Unix.unlink temp with
      | Unix.Unix_error _ -> ());
      Error (Printf.sprintf "write %s: %s" path (Unix.error_message e))

(* Both writers, [upsert] and [remove_entries], read the crontab, change the
   lines and write it back, so two of them at once would each write from a read
   the other had already outdated. They take this advisory lock around the whole
   read-modify-write. The lock file lives in the temporary directory, not the
   spool: cron reads every file in the spool as some user's crontab. Both
   writers run in the orchestrator container, so its temporary directory is the
   one place they share. *)
let lock_path =
  Filename.concat (Filename.get_temp_dir_name ()) "bondi-crontab.lock"

let with_crontab_lock (f : unit -> (_, string) result) : (_, string) result =
  match Unix.openfile lock_path [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 with
  | exception Unix.Unix_error (e, _, _) ->
      Error
        (Printf.sprintf "could not open the crontab lock %s: %s" lock_path
           (Unix.error_message e))
  | fd ->
      Fun.protect
        ~finally:(fun () -> Unix.close fd)
        (fun () ->
          match Unix.lockf fd Unix.F_LOCK 0 with
          | exception Unix.Unix_error (e, _, _) ->
              Error
                (Printf.sprintf "could not lock %s: %s" lock_path
                   (Unix.error_message e))
          | () -> f ())

let write_crontab contents = write_crontab_at crontab_path contents

(* Touch the spool directory so cron detects the change. Cron checks directory mtime,
   not file mtime; modifying a file in place does not update the directory. *)
let touch_dir dir : (unit, string) result =
  try
    let now = Unix.time () in
    Unix.utimes dir now now;
    Ok ()
  with
  | Unix.Unix_error (e, _, _) ->
      Error (Printf.sprintf "touch %s: %s" dir (Unix.error_message e))

let touch_spool_dir () = touch_dir crontab_spool_dir

(* An entry inside the section, as the merge can address it. A closed variant
   rather than a [string option] beside the line: the merge has to answer for
   the nameless entry, and the compiler is what makes it. An entry is Anonymous
   when neither reader names it -- a hand-written line, or one whose payload
   carries no job -- and such an entry cannot be merged by name, which is the
   whole reason it has to be carried through rather than looked up. *)
type section_entry =
  | Named of { name : string; line : string }
  | Anonymous of string

(* Both shapes, one name. The exec reader is asked first because it is the shape
   this module writes; a line it names carries no [-d '] payload for the legacy
   reader to find, so the two cannot both answer. *)
let name_of_section_line line =
  match job_name_from_exec_line line with
  | Some name -> Some name
  | None -> job_name_from_cron_line line

let malformed_section = "the Bondi section of the crontab is malformed: "

(* The refusal for a crontab whose markers do not balance. It names which of the
   three malformations it is and nothing else -- not the line, not the contents
   of the position it stopped at, not a payload. Every line in a crontab may be
   a job's payload including its credentials, and this text is returned to
   whoever ran the subcommand, mailed by cron and shipped with the diagnostics
   stream; the convention that a decode error carries the input it rejected is
   inverted here for that reason. The three sentences are pairwise distinct, so
   the message alone
   answers which defect an operator is going to look for.

   A message rather than a classified failure: this module's other error path is
   a string, both callers turn the refusal straight back into one, and neither
   caller asks it what exit code it deserves. A vocabulary no consumer reads is
   a vocabulary that goes out of step with the ones that do. *)
let refusal_of_malformation : Bondi_common.Cron_section.malformation -> string =
  function
  | End_without_begin ->
      malformed_section ^ "an end marker closes a section that was never opened"
  | Begin_without_end ->
      malformed_section ^ "a begin marker opens a section the file never closes"
  | Nested_begin ->
      malformed_section
      ^ "a begin marker opens a section inside one already open"

(* A blank line inside the section is an entry of neither shape: it is dropped
   here rather than carried, which is why parse_listed_jobs gives it no position
   and the merge does not write it back. Whether a line inside the section
   counts as an entry is Bondi_common.Cron_section's answer, so the position
   this module addresses and the position the client reports are one rule. *)
let entry_of_section_line line =
  if not (Bondi_common.Cron_section.is_entry_line line) then None
  else
    match name_of_section_line line with
    | Some name -> Some (Named { name; line })
    | None -> Some (Anonymous line)

(* Split the crontab into the lines outside the section and the entries inside
   it, both in their original order and, inside the section, byte for byte.

   The walk is not this module's. Where the section is, what an unbalanced
   marker does and whether a marker an editor left whitespace on is still a
   marker are decided in one place for both libraries, so the file the
   orchestrator writes and the file the client reads back are cut the same way.
   This module keeps only what an entry is, which is the half the client has no
   use for.

   An unbalanced marker is a refusal rather than a section read short. Answering
   it as no section is what appended a second section beneath the first, leaving
   a job's old line outside the markers and its new line inside them, both
   firing. A crontab already in that state is not refused -- both its sections
   balance -- and every section's entries arrive here in one list, so the merge
   below writes them back as one section and the box heals. *)
let split_bondi_section lines =
  match Bondi_common.Cron_section.split_lines lines with
  | Error malformation -> Error (refusal_of_malformation malformation)
  | Ok Bondi_common.Cron_section.{ before; section; after } ->
      let entries =
        match section with
        | None -> []
        | Some section_lines ->
            List.filter_map entry_of_section_line section_lines
      in
      Ok (before @ after, entries)

let name_of_entry = function
  | Named { name; _ } -> Some name
  | Anonymous _ -> None

let line_of_entry = function
  | Named { line; _ } -> line
  | Anonymous line -> line

(* Merge deploy jobs into the existing Bondi section. A job the deploy names
   replaces whichever shape held it, in the place that shape held; every other
   entry -- a job the deploy does not name, and a line no reader names -- is
   emitted as it was read. Jobs the section did not hold follow, in the order
   given. None or an empty list removes the section.

   A section can hold one name twice: a restored backup, or a hand edit applied
   to half the file, leaves a legacy line and an exec line for the same job side
   by side. Rewriting each of them in place would emit the job's line twice and
   fire the job twice a schedule, so the first entry a deploy names is replaced
   and later entries of that name are dropped. The written names are carried
   through the fold for exactly that: the answer depends on what has already
   been emitted, which a map over the entries cannot see.

   A crontab holding two whole sections is collapsed for the same reason: the
   markers written back are one pair, whichever number the file arrived with,
   and the entries of every section it held are merged into that one. Otherwise
   each deploy updates one section and leaves the other stale, and both fire. *)
let merge_bondi_section (cron_jobs : Strategy.Simple.cron_job list option)
    (lines : string list) : (string list, string) result =
  let* outside, entries = split_bondi_section lines in
  let trimmed =
    outside |> List.map String.trim |> List.filter (fun l -> l <> "")
  in
  match cron_jobs with
  | None
  | Some [] ->
      Ok trimmed
  | Some jobs ->
      let deployed name =
        List.find_opt
          (fun (c : Strategy.Simple.cron_job) -> String.equal c.name name)
          jobs
      in
      let kept =
        entries
        |> List.fold_left
             (fun (written, acc) entry ->
               match entry with
               | Anonymous line -> (written, line :: acc)
               | Named { name; line } -> (
                   match deployed name with
                   | None -> (written, line :: acc)
                   | Some job ->
                       if List.exists (String.equal name) written then
                         (written, acc)
                       else (name :: written, entry_of_cron_job job :: acc)))
             ([], [])
        |> snd
        |> List.rev
      in
      let held = List.filter_map name_of_entry entries in
      let added =
        jobs
        |> List.filter (fun (c : Strategy.Simple.cron_job) ->
            not (List.exists (String.equal c.name) held))
        |> List.map entry_of_cron_job
      in
      (* Assembled by the module that cut the file rather than by hand here, so
         the markers this writes and the markers both libraries look for cannot
         come apart. *)
      Ok
        (Bondi_common.Cron_section.join
           { before = trimmed; section = Some (kept @ added); after = [] })

let upsert (cron_jobs : Strategy.Simple.cron_job list option) :
    (unit, string) result =
  with_crontab_lock (fun () ->
      let* current = read_crontab () in
      let lines = String.split_on_char '\n' current in
      let* merged = merge_bondi_section cron_jobs lines in
      let contents = string_of_lines merged in
      let* () = write_crontab contents in
      touch_spool_dir ())

(* The two shapes a line inside the section can have, plus the answer for one
   that is neither. A closed variant rather than nested options: when the
   legacy scanner goes, [Legacy] loses its only producer and warning 37 makes
   the deletion a compiler event rather than a silent change of behaviour. *)
type line_shape =
  | Exec of string  (** the job name, taken from its run file's path *)
  | Legacy of string  (** the line, for the surviving [curl] scanner *)
  | Unrecognised  (** neither reader can address it *)

let shape_of_line line =
  match job_name_from_exec_line line with
  | Some name -> Exec name
  | None -> (
      match json_from_cron_line line with
      | Some _ -> Legacy line
      | None -> Unrecognised)

(* Decoded through the same record the writer encodes, so the file and the
   generator are one contract. Nothing about the file's contents reaches the
   answer on any failing path: [Unreadable] carries a position and has nowhere
   to put a payload. *)
let resolve_exec_line ~read_file ~position name =
  match read_file (Cron_secrets.run_file_of name) with
  | None -> Unreadable { position }
  | Some contents -> (
      match Yojson.Safe.from_string contents with
      | exception Yojson.Json_error _ -> Unreadable { position }
      | json -> (
          match run_payload_of_yojson json with
          | Error _ -> Unreadable { position }
          | Ok payload ->
              if String.equal payload.job name then
                Job { name; image = payload.image }
              else Unreadable { position }))

let resolve_legacy_line ~position line =
  match (job_name_from_cron_line line, image_from_cron_line line) with
  | Some name, Some image -> Job { name; image }
  | Some _, None
  | None, Some _
  | None, None ->
      Unreadable { position }

let resolve_line ~read_file ~position line =
  match shape_of_line line with
  | Exec name -> resolve_exec_line ~read_file ~position name
  | Legacy legacy -> resolve_legacy_line ~position legacy
  | Unrecognised -> Unreadable { position }

(* The section as split_bondi_section reads it, each entry resolved as far as it
   can be. A position is the entry's place in that list counting from one, so
   blank lines take no position -- they were never entries. Reading the section
   through the merge's own walk is what makes "the entry at position 3" mean the
   same line to a report and to the next rewrite; the same way
   Crontab_listing.scan counts, the crontab being split on newlines, a trailing
   newline alone would otherwise become an entry. *)
let parse_listed_jobs ~read_file (lines : string list) :
    (listed_job list, string) result =
  let* _outside, entries = split_bondi_section lines in
  Ok
    (List.mapi
       (fun index entry ->
         resolve_line ~read_file ~position:(index + 1) (line_of_entry entry))
       entries)

(* What a run file may be, before anything looks at it. The whole file is read
   into memory first, and the path is root-owned and written by this server, so
   an oversized one is a fault rather than an attack -- but Remote_exec bounds
   its own interpolated output for the same reason, and an unbounded read beside
   a bounded one is the asymmetry that gets copied. 64 KB is far past any
   payload run_payload_of_cron_job produces; a file longer than this is read
   short, does not decode, and reports as Unreadable.

   Narrowed to the two exceptions a read raises. A catch-all here would answer
   Stdlib.Exit or Stack_overflow with "this entry is unreadable" and send an
   operator to look at a file that is fine. *)
let run_file_size_limit = 65536

let read_job_file path =
  try
    let ic = open_in_bin path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        Some
          (really_input_string ic
             (min (in_channel_length ic) run_file_size_limit)))
  with
  | Sys_error _ -> None
  | End_of_file -> None

(* A read for reporting, which is not the read [read_crontab] performs. That one
   answers a rewrite, where a file that cannot be opened and a file that is not
   there are the same thing -- both mean "start from nothing" -- and it takes
   the module's own path. This one answers a comparison, where the two are
   opposite: a crontab that is not there is a host firing none of Bondi's jobs,
   which is an answer, and a crontab that would not open is no answer at all,
   because reporting it as empty would name every one of the host's payload
   files as belonging to a job nothing fires.

   [Unix.stat] is what separates them. [open_in] raises [Sys_error] for a file
   that is absent and for one the process may not read, with the distinction
   only in the message text, and matching on that text is matching on libc's
   wording. [observed -- 2026-09-12] OCaml 5.3 on this box, running as uid 1000:
   on a path nothing made, [Unix.stat] raises [ENOENT] and [open_in] raises
   [Sys_error "<path>: No such file or directory"]; on /etc/shadow, mode 400
   owned by root, [Unix.stat] raises nothing at all and [open_in] raises
   [Sys_error "/etc/shadow: Permission denied"]. So the stat sorts absent from
   present and the open is still what decides whether a present file can be
   read.

   The read itself is the third refusal, and neither of those two reaches it: a
   path that stats and opens can still not be a file whose length is a length or
   whose bytes can be taken, and [Sys_error] is what says so. A directory is the
   ordinary way to arrive here rather than an exotic one -- Docker creates a
   directory on the host for any bind-mount source that does not exist, so a
   [crontab_path] pointed at a mount that was never made is a directory that
   stats and opens. [observed -- 2026-09-12] OCaml 5.3 on this box: on a
   directory, [Unix.stat] and [open_in] both succeed and [really_input_string]
   raises [Sys_error "Invalid argument"]. A non-seekable file refuses
   [in_channel_length] the same way. The answer owed is the one an unreadable
   file gets -- none -- because an exception here leaves this module's caller,
   whose written contract is that a reading it cannot take is an [Error] and
   never a raise. *)
let read_crontab_at path =
  match Unix.stat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Some ""
  | exception Unix.Unix_error _ -> None
  | _stats -> (
      match open_in path with
      | exception Sys_error _ -> None
      | ic ->
          Fun.protect
            ~finally:(fun () -> close_in_noerr ic)
            (fun () ->
              match really_input_string ic (in_channel_length ic) with
              | contents -> Some contents
              | exception End_of_file -> None
              | exception Sys_error _ -> None))

(* The exec reader alone, where [name_of_section_line] above asks the legacy
   reader too. A legacy line carries the whole job on the line, so it has no
   payload files and never had any; naming it here would report every live
   legacy line as a job whose files are gone and tell the operator to delete a
   line that works. The client's reader makes the same choice, and the two ends
   compare like for like because of it. *)
let section_job_names ~crontab_path =
  match read_crontab_at crontab_path with
  | None -> None
  | Some contents -> (
      let lines = String.split_on_char '\n' contents in
      match Bondi_common.Cron_section.split_lines lines with
      | Error _ -> None
      | Ok { before = _; section = None; after = _ } -> Some []
      | Ok { before = _; section = Some section; after = _ } ->
          Some
            (section
            |> List.filter Bondi_common.Cron_section.is_entry_line
            |> List.filter_map job_name_from_exec_line))

let list_scheduled_jobs () : (listed_job list, string) result =
  let* contents = read_crontab () in
  let lines = String.split_on_char '\n' contents in
  parse_listed_jobs ~read_file:read_job_file lines

(* Where a removal's walk stands: between sections, or inside one. *)
type place = Outside | Inside

let flip = function
  | Outside -> Inside
  | Inside -> Outside

(* The splice walks the lines itself rather than rebuilding them from
   Cron_section's split. The split holds the markers trimmed of how they were
   written, and it gathers the lines between two sections into [after], so a
   file rebuilt from it changes bytes the removal never meant to touch. What the
   walk does take from that module is everything that decides where a section
   is: split_lines refuses the file first, so the markers the walk toggles at
   are known to alternate, and is_marker_line is the recogniser split_lines
   itself uses. Whether a line names a job is entry_of_section_line's answer,
   the same one the merge addresses entries by.

   A line is dropped only inside a section, only when it is an entry, and only
   when that entry's name is one of [names]. Every other line is passed through
   as the very string it arrived as. *)
let remove_from_bondi_section ~(jobs : string list) (lines : string list) :
    (string list * string list, string) result =
  match Bondi_common.Cron_section.split_lines lines with
  | Error malformation -> Error (refusal_of_malformation malformation)
  | Ok _ ->
      let named_for_removal line =
        match entry_of_section_line line with
        | Some (Named { name; _ }) when List.exists (String.equal name) jobs ->
            Some name
        | Some (Named _)
        | Some (Anonymous _)
        | None ->
            None
      in
      let note name dropped =
        if List.exists (String.equal name) dropped then dropped
        else name :: dropped
      in
      let rec walk place kept dropped = function
        | [] -> (List.rev kept, List.rev dropped)
        | line :: rest -> (
            match
              ( Bondi_common.Cron_section.is_marker_line line,
                place,
                named_for_removal line )
            with
            | true, (Outside | Inside), (Some _ | None) ->
                walk (flip place) (line :: kept) dropped rest
            | false, Inside, Some name ->
                walk place kept (note name dropped) rest
            | false, Inside, None
            | false, Outside, (Some _ | None) ->
                walk place (line :: kept) dropped rest)
      in
      Ok (walk Outside [] [] lines)

(* Read with read_crontab_at, not read_crontab: a removal told "nothing is
   there" by a crontab it could not open would answer that it removed nothing,
   which a caller cannot tell from a box that never held the job.

   The lines are joined back with String.concat alone, the exact inverse of the
   split_on_char that cut them. string_of_lines appends a newline, which is
   right for a crontab the merge rebuilds and wrong here: a file that ended in a
   newline would gain a second one, and a file that did not would gain one. *)
let remove_entries ~crontab_path ~spool_dir (names : string list) :
    (string list, string) result =
  with_crontab_lock (fun () ->
      match read_crontab_at crontab_path with
      | None ->
          Error
            (Printf.sprintf "the crontab at %s could not be read" crontab_path)
      | Some contents -> (
          let lines = String.split_on_char '\n' contents in
          let* kept, removed = remove_from_bondi_section ~jobs:names lines in
          match removed with
          | [] -> Ok []
          | _ :: _ ->
              let* () =
                write_crontab_at crontab_path (String.concat "\n" kept)
              in
              let* () = touch_dir spool_dir in
              Ok removed))
