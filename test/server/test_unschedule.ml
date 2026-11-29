open Alcotest
module Unschedule = Bondi_server.Unschedule
module Unschedule_document = Bondi_common.Unschedule_document
module Handler_error = Bondi_server.Handler_error

let contains = Test_helpers.contains
let exec_line = Test_helpers.exec_line
let marker_begin = "# BEGIN BONDI CRON"
let marker_end = "# END BONDI CRON"

(* A line an operator wrote, outside the markers. Its command is distinctive so
   a refusal that echoed it would be caught. *)
let hand_line = "15 4 * * * /usr/local/bin/rotate-ledgers-7c1e"
let long_ago = 1000.
let crontab_with lines = String.concat "\n" lines

let bytes_of path =
  In_channel.with_open_bin path (fun ic -> In_channel.input_all ic)

let mtime_of path = (Unix.stat path).Unix.st_mtime
let exists = Sys.file_exists

let write_file path contents =
  Out_channel.with_open_bin path (fun oc ->
      Out_channel.output_string oc contents)

let both_files = [ ("run.json", {|{"job":"x"}|}); ("env", "TOKEN=s3cr3t\n") ]

let plant ~dir files =
  if not (exists dir) then Unix.mkdir dir 0o700;
  List.iter
    (fun (name, contents) -> write_file (Filename.concat dir name) contents)
    files

(* A box of the test's own: a spool directory holding the crontab, and a cron
   root beside it. [base] holds both, so a name that escapes the root by one
   [..] lands in a directory the test owns and can plant a file in. The
   crontab's and the spool's mtimes start long ago so a write is visible. *)
let with_box contents body =
  Test_helpers.with_temp_dir "bondi-unschedule" (fun base ->
      let spool_dir = Filename.concat base "spool" in
      let payload_root = Filename.concat base "cron" in
      Unix.mkdir spool_dir 0o700;
      Unix.mkdir payload_root 0o700;
      let crontab_path = Filename.concat spool_dir "root" in
      write_file crontab_path contents;
      Unix.utimes crontab_path long_ago long_ago;
      Unix.utimes spool_dir long_ago long_ago;
      body ~base ~crontab_path ~spool_dir ~payload_root)

let request jobs =
  Yojson.Safe.to_string
    (Unschedule_document.request_to_yojson { Unschedule_document.jobs })

let removed =
  testable
    (fun ppf (r : Unschedule_document.removed) ->
      Format.fprintf ppf "{job=%S; line_removed=%b; files_removed=%b}" r.job
        r.line_removed r.files_removed)
    ( = )

let class_of = function
  | Handler_error.Invalid_request _ -> "Invalid_request"
  | Handler_error.Orchestrator_failure _ -> "Orchestrator_failure"
  | Handler_error.Not_ready _ -> "Not_ready"

let answered ~crontab_path ~spool_dir ~payload_root jobs =
  match
    Unschedule.unschedule ~crontab_path ~spool_dir ~payload_root (request jobs)
  with
  | Ok answer -> answer.Unschedule_document.removed
  | Error error ->
      failf "unschedule should answer, but refused (%s): %s" (class_of error)
        (Handler_error.message error)

let refused ~crontab_path ~spool_dir ~payload_root jobs =
  match
    Unschedule.unschedule ~crontab_path ~spool_dir ~payload_root (request jobs)
  with
  | Ok answer ->
      failf "unschedule should refuse, but answered %d entries"
        (List.length answer.Unschedule_document.removed)
  | Error error -> error

let entry ~job ~line ~files =
  { Unschedule_document.job; line_removed = line; files_removed = files }

let two_jobs =
  crontab_with
    [
      hand_line; marker_begin; exec_line "old"; exec_line "kept"; marker_end; "";
    ]

let test_unschedule_removes_line_and_files () =
  with_box two_jobs (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      let old_dir = Filename.concat payload_root "old" in
      let kept_dir = Filename.concat payload_root "kept" in
      plant ~dir:old_dir both_files;
      plant ~dir:kept_dir both_files;
      check (list removed) "old's line and files are answered as removed"
        [ entry ~job:"old" ~line:true ~files:true ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "old" ]);
      check string "the crontab holds every line but old's"
        (crontab_with
           [ hand_line; marker_begin; exec_line "kept"; marker_end; "" ])
        (bytes_of crontab_path);
      check bool "the line outside the markers is kept byte for byte" true
        (String.starts_with ~prefix:(hand_line ^ "\n") (bytes_of crontab_path));
      check bool "old's run file is gone" false
        (exists (Filename.concat old_dir "run.json"));
      check bool "old's env file is gone" false
        (exists (Filename.concat old_dir "env"));
      check bool "old's directory is gone" false (exists old_dir);
      check bool "the spool is bumped so cron re-reads the crontab" true
        (mtime_of spool_dir > long_ago);
      (* The affirmative arm: the job not asked for keeps both. *)
      check bool "kept's run file survives" true
        (exists (Filename.concat kept_dir "run.json"));
      check bool "kept's env file survives" true
        (exists (Filename.concat kept_dir "env")))

let test_unschedule_line_without_files () =
  with_box two_jobs (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      check (list removed) "a line with no files: the line goes, no files did"
        [ entry ~job:"old" ~line:true ~files:false ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "old" ]));
  (* The affirmative arm: the same crontab, with old's files there. *)
  with_box two_jobs (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      plant ~dir:(Filename.concat payload_root "old") both_files;
      check (list removed) "with its files there, they are answered as removed"
        [ entry ~job:"old" ~line:true ~files:true ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "old" ]))

let test_unschedule_name_not_in_section () =
  with_box two_jobs (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      let gone_dir = Filename.concat payload_root "gone" in
      plant ~dir:gone_dir both_files;
      check (list removed)
        "a name the section does not hold has no line, and its files still go"
        [ entry ~job:"gone" ~line:false ~files:true ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "gone" ]);
      check string "the crontab's bytes are as they were" two_jobs
        (bytes_of crontab_path);
      check (float 0.) "the crontab's mtime is as it was" long_ago
        (mtime_of crontab_path);
      check bool "gone's directory is removed" false (exists gone_dir);
      (* The affirmative arm, on the same crontab: a name it holds rewrites it. *)
      check (list removed) "a name the section holds is answered as removed"
        [
          entry ~job:"gone" ~line:false ~files:false;
          entry ~job:"kept" ~line:true ~files:false;
        ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "gone"; "kept" ]);
      check bool "and the crontab is rewritten" false
        (String.equal two_jobs (bytes_of crontab_path)))

(* Markers that do not balance are refused before any file is touched, and the
   refusal quotes no line. The affirmative arm is the same files under a
   crontab that balances, which go. *)
let test_unschedule_refused_crontab_keeps_files () =
  let unbalanced =
    crontab_with [ hand_line; marker_begin; exec_line "old"; "" ]
  in
  with_box unbalanced (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      let old_dir = Filename.concat payload_root "old" in
      plant ~dir:old_dir both_files;
      let error = refused ~crontab_path ~spool_dir ~payload_root [ "old" ] in
      check string "it is the box's failure, not the request's"
        "Orchestrator_failure" (class_of error);
      let message = Handler_error.message error in
      List.iter
        (fun needle ->
          check bool
            (Printf.sprintf "the refusal holds no %S" needle)
            false (contains ~needle message))
        [ "rotate-ledgers"; "docker exec"; "s3cr3t" ];
      check string "the crontab is as it was" unbalanced (bytes_of crontab_path);
      check string "old's run file is untouched" {|{"job":"x"}|}
        (bytes_of (Filename.concat old_dir "run.json"));
      check string "old's env file is untouched" "TOKEN=s3cr3t\n"
        (bytes_of (Filename.concat old_dir "env")));
  with_box two_jobs (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      plant ~dir:(Filename.concat payload_root "old") both_files;
      check (list removed) "under a balanced crontab the same files go"
        [ entry ~job:"old" ~line:true ~files:true ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "old" ]))

let test_unschedule_unsafe_name_refused () =
  with_box two_jobs (fun ~base ~crontab_path ~spool_dir ~payload_root ->
      let escaped = Filename.concat base "etc" in
      let old_dir = Filename.concat payload_root "old" in
      plant ~dir:escaped both_files;
      plant ~dir:old_dir both_files;
      let error =
        refused ~crontab_path ~spool_dir ~payload_root [ "old"; "../etc" ]
      in
      check string "it is the request's mistake" "Invalid_request"
        (class_of error);
      let message = Handler_error.message error in
      check bool
        (Printf.sprintf "the refusal %S names the name" message)
        true
        (contains ~needle:"../etc" message);
      check bool
        (Printf.sprintf
           "the refusal %S does not send the operator to bondi.yaml" message)
        false
        (contains ~needle:"bondi.yaml" message);
      check bool
        (Printf.sprintf "the refusal %S names no path on the box" message)
        false
        (contains ~needle:base message);
      check bool "the file the name leads to survives" true
        (exists (Filename.concat escaped "env"));
      check string "no line goes, not even the safe name's" two_jobs
        (bytes_of crontab_path);
      check bool "nor the safe name's files" true
        (exists (Filename.concat old_dir "env"));
      (* The affirmative arm: the safe name alone, on the same box. *)
      check (list removed) "the safe name alone is removed"
        [ entry ~job:"old" ~line:true ~files:true ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "old" ]));
  (* Before any read: a crontab that would be refused is not reached, so the
     refusal is the name's. *)
  with_box
    (crontab_with [ marker_begin; "" ])
    (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      check string "the name is refused before the crontab is read"
        "Invalid_request"
        (class_of (refused ~crontab_path ~spool_dir ~payload_root [ "../etc" ])))

(* Lines before files, so no line fires a job whose files are gone: a crontab
   that will not take the write leaves every file in place. The affirmative arm
   is the same box with the crontab writable. *)
let test_unschedule_lines_before_files () =
  check bool "the suite does not run as root, or this arm proves nothing" false
    (Int.equal (Unix.geteuid ()) 0);
  with_box two_jobs (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      let old_dir = Filename.concat payload_root "old" in
      plant ~dir:old_dir both_files;
      Unix.chmod spool_dir 0o500;
      check string "a crontab that will not take the write is the box's failure"
        "Orchestrator_failure"
        (class_of (refused ~crontab_path ~spool_dir ~payload_root [ "old" ]));
      check bool "old's run file is still there" true
        (exists (Filename.concat old_dir "run.json"));
      check bool "old's env file is still there" true
        (exists (Filename.concat old_dir "env"));
      Unix.chmod spool_dir 0o700;
      check (list removed) "the same box, writable, removes both"
        [ entry ~job:"old" ~line:true ~files:true ]
        (answered ~crontab_path ~spool_dir ~payload_root [ "old" ]))

(* One job's directory holds a file Bondi did not write, so it will not go. The
   job after it in the request still loses its files, and the refusal says
   whose lines went and which path stayed. The affirmative arm is the job
   asked for after it, whose files go. *)
let test_unschedule_files_failure_attempts_every_job () =
  with_box two_jobs (fun ~base:_ ~crontab_path ~spool_dir ~payload_root ->
      let old_dir = Filename.concat payload_root "old" in
      let kept_dir = Filename.concat payload_root "kept" in
      plant ~dir:old_dir (("notes.txt", "mine") :: both_files);
      plant ~dir:kept_dir both_files;
      let error =
        refused ~crontab_path ~spool_dir ~payload_root [ "old"; "kept" ]
      in
      check string "it is the box's failure" "Orchestrator_failure"
        (class_of error);
      let message = Handler_error.message error in
      check bool
        (Printf.sprintf "the refusal %S names the directory that stayed" message)
        true
        (contains ~needle:old_dir message);
      check bool
        (Printf.sprintf "the refusal %S names a job whose line went" message)
        true
        (contains ~needle:"old, kept" message);
      check bool "the file Bondi did not write stays" true
        (exists (Filename.concat old_dir "notes.txt"));
      check bool "the next job's env file is gone all the same" false
        (exists (Filename.concat kept_dir "env"));
      check bool "and its directory" false (exists kept_dir);
      check string "both lines are out of the crontab"
        (crontab_with [ hand_line; marker_begin; marker_end; "" ])
        (bytes_of crontab_path))

let () =
  run "Unschedule"
    [
      ( "unschedule",
        [
          test_case "removes the line and both files" `Quick
            test_unschedule_removes_line_and_files;
          test_case "a line without files" `Quick
            test_unschedule_line_without_files;
          test_case "a name not in the section" `Quick
            test_unschedule_name_not_in_section;
          test_case "a refused crontab keeps the files" `Quick
            test_unschedule_refused_crontab_keeps_files;
          test_case "an unsafe name is refused" `Quick
            test_unschedule_unsafe_name_refused;
          test_case "lines go before files" `Quick
            test_unschedule_lines_before_files;
          test_case "a job's files failing does not stop the next's" `Quick
            test_unschedule_files_failure_attempts_every_job;
        ] );
    ]
