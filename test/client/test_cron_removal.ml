open Alcotest
module Cron_removal = Bondi_client.Cron_removal
module Listing = Bondi_client.Crontab_listing
module Cron_payload = Bondi_client.Cron_payload
module Cron_exec_line = Bondi_common.Cron_exec_line

let contains hay needle = Test_helpers.contains ~needle hay
let server = "203.0.113.9"

(* At the floor [unschedule] arrived in, and one release below it. *)
let wanted_version = "0.33.0"
let old_version = "0.32.0"

let files_of jobs =
  List.concat_map
    (fun job ->
      [ Cron_exec_line.run_file_of job; Cron_exec_line.env_file_of job ])
    jobs

let payloads files = Cron_payload.Payloads { files }
let section entries = Listing.Section { entries }

let verdict_of ?(wanted_version = wanted_version) ~declared ~crontab payloads =
  Cron_removal.verdict ~declared ~wanted_version ~crontab ~payloads

let show_files = function
  | Cron_removal.Both -> "Both"
  | Cron_removal.Run_only -> "Run_only"
  | Cron_removal.Env_only -> "Env_only"
  | Cron_removal.No_files -> "No_files"

let show_candidate (c : Cron_removal.candidate) =
  Printf.sprintf "{job=%s; files=%s}" c.job (show_files c.files)

let show_ints ints = String.concat ";" (List.map string_of_int ints)
let show_strings strings = String.concat ";" strings

let show_malformation = function
  | Listing.End_without_begin -> "End_without_begin"
  | Listing.Begin_without_end -> "Begin_without_end"
  | Listing.Nested_begin -> "Nested_begin"

let show_not_checked = function
  | Cron_removal.Crontab_malformed m ->
      "Crontab_malformed " ^ show_malformation m
  | Cron_removal.Crontab_unreadable message -> "Crontab_unreadable " ^ message
  | Cron_removal.Payloads_unread { message; jobs; unnamed } ->
      Printf.sprintf "Payloads_unread {%s; [%s]; unnamed=[%s]}" message
        (show_strings jobs) (show_ints unnamed)
  | Cron_removal.Orchestrator_too_old { refusal; jobs; unnamed } ->
      Printf.sprintf "Orchestrator_too_old {%s; [%s]; unnamed=[%s]}" refusal
        (show_strings jobs) (show_ints unnamed)

let show_verdict = function
  | Cron_removal.Nothing_to_remove { unnamed } ->
      Printf.sprintf "Nothing_to_remove {unnamed=[%s]}" (show_ints unnamed)
  | Cron_removal.Remove { candidates; unnamed } ->
      Printf.sprintf "Remove {candidates=[%s]; unnamed=[%s]}"
        (String.concat "; " (List.map show_candidate candidates))
        (show_ints unnamed)
  | Cron_removal.Not_checked not_checked ->
      "Not_checked " ^ show_not_checked not_checked

(* Every constructor is rendered in full, so comparing renderings compares
   values, and a failure prints both. *)
let verdict_t = testable (Fmt.of_to_string show_verdict) ( = )

let test_undeclared_named_entry_is_candidate () =
  check verdict_t "old is listed with both its files"
    (Cron_removal.Remove
       {
         candidates = [ { job = "old"; files = Cron_removal.Both } ];
         unnamed = [];
       })
    (verdict_of ~declared:[ "kept" ]
       ~crontab:(section [ Listing.Named "old"; Listing.Named "kept" ])
       (payloads (files_of [ "old"; "kept" ])))

(* The absence and its affirmative arm share the fixture: the same section and
   directory list [kept] the moment the manifest stops declaring it. *)
let test_declared_never_candidate () =
  let crontab = section [ Listing.Named "old"; Listing.Named "kept" ] in
  let listing = payloads (files_of [ "old"; "kept" ]) in
  check verdict_t "every job declared"
    (Cron_removal.Nothing_to_remove { unnamed = [] })
    (verdict_of ~declared:[ "kept"; "old" ] ~crontab listing);
  check verdict_t "the same section once kept is no longer declared"
    (Cron_removal.Remove
       {
         candidates = [ { job = "kept"; files = Cron_removal.Both } ];
         unnamed = [];
       })
    (verdict_of ~declared:[ "old" ] ~crontab listing)

let cron_job name ip_address : Bondi_client.Config_file.cron_job =
  {
    name;
    image = Test_helpers.image_reference "img";
    schedule = Test_helpers.cron_schedule "* * * * *";
    network = None;
    env_vars = None;
    secret_env_vars = None;
    registry_user = None;
    registry_pass = None;
    alert_sinks = None;
    exit_code_severities = None;
    server = { ip_address; ssh = None; port = None };
  }

(* Server A is set up with the names the manifest declares for A. A job the
   manifest declares only for B is in nothing A's verdict reads unless A's own
   section holds it, and then it is A's to remove. *)
let test_other_servers_job_not_listed () =
  let config_jobs =
    Some [ cron_job "a-job" "10.0.0.1"; cron_job "b-job" "10.0.0.2" ]
  in
  let declared =
    Bondi_client.Config_file.declared_for_server ~ip_address:"10.0.0.1"
      config_jobs
  in
  let listing = payloads (files_of [ "a-job"; "b-job" ]) in
  check verdict_t "A's section holds A's job only"
    (Cron_removal.Nothing_to_remove { unnamed = [] })
    (verdict_of ~declared ~crontab:(section [ Listing.Named "a-job" ]) listing);
  check verdict_t "A's section holding B's job lists it on A"
    (Cron_removal.Remove
       {
         candidates = [ { job = "b-job"; files = Cron_removal.Both } ];
         unnamed = [];
       })
    (verdict_of ~declared
       ~crontab:(section [ Listing.Named "a-job"; Listing.Named "b-job" ])
       listing)

let test_line_without_files_is_candidate () =
  let crontab =
    section [ Listing.Named "gone"; Listing.Named "run"; Listing.Named "env" ]
  in
  check verdict_t "each line annotated with what the directory holds"
    (Cron_removal.Remove
       {
         candidates =
           [
             { job = "gone"; files = Cron_removal.No_files };
             { job = "run"; files = Cron_removal.Run_only };
             { job = "env"; files = Cron_removal.Env_only };
           ];
         unnamed = [];
       })
    (verdict_of ~declared:[] ~crontab
       (payloads
          [ Cron_exec_line.run_file_of "run"; Cron_exec_line.env_file_of "env" ]));
  check verdict_t "a directory the host says is not there holds no file"
    (Cron_removal.Remove
       {
         candidates = [ { job = "gone"; files = Cron_removal.No_files } ];
         unnamed = [];
       })
    (verdict_of ~declared:[ "run"; "env" ] ~crontab Cron_payload.Root_absent)

(* Files with no line fire nothing and are not removed. The affirmative arm is
   the same directory once a line names [orphan]. *)
let test_files_without_line_not_candidate () =
  let listing = payloads (files_of [ "orphan" ]) in
  check verdict_t "files and no line"
    (Cron_removal.Nothing_to_remove { unnamed = [] })
    (verdict_of ~declared:[] ~crontab:(section []) listing);
  check verdict_t "files and no section"
    (Cron_removal.Nothing_to_remove { unnamed = [] })
    (verdict_of ~declared:[] ~crontab:Listing.No_section listing);
  check verdict_t "the same files once a line names them"
    (Cron_removal.Remove
       {
         candidates = [ { job = "orphan"; files = Cron_removal.Both } ];
         unnamed = [];
       })
    (verdict_of ~declared:[]
       ~crontab:(section [ Listing.Named "orphan" ])
       listing)

let test_unnamed_entries_reported_never_candidates () =
  let crontab =
    section
      [
        Listing.Named "kept";
        Listing.Unnamed { position = 2 };
        Listing.Named "old";
      ]
  in
  let listing = payloads (files_of [ "kept"; "old" ]) in
  check verdict_t "unnamed kept, by position, beside a candidate"
    (Cron_removal.Remove
       {
         candidates = [ { job = "old"; files = Cron_removal.Both } ];
         unnamed = [ 2 ];
       })
    (verdict_of ~declared:[ "kept" ] ~crontab listing);
  let nothing = verdict_of ~declared:[ "kept"; "old" ] ~crontab listing in
  check verdict_t "unnamed kept with nothing to remove"
    (Cron_removal.Nothing_to_remove { unnamed = [ 2 ] })
    nothing;
  check (list string) "the removal list prints the position"
    [
      "entry 2 of the Bondi crontab section on server 203.0.113.9 could not be \
       read as a job, so it is kept";
    ]
    (Cron_removal.removal_list ~server nothing);
  check (list string) "no unnamed entry, nothing to print" []
    (Cron_removal.removal_list ~server
       (Cron_removal.Nothing_to_remove { unnamed = [] }))

let test_unread_sources_not_checked () =
  let crontab = section [ Listing.Named "old" ] in
  let listing = payloads (files_of [ "old" ]) in
  check verdict_t "markers that do not balance"
    (Cron_removal.Not_checked
       (Cron_removal.Crontab_malformed Listing.Nested_begin))
    (verdict_of ~declared:[] ~crontab:(Listing.Malformed Listing.Nested_begin)
       listing);
  check verdict_t "a crontab not read"
    (Cron_removal.Not_checked (Cron_removal.Crontab_unreadable "refused"))
    (verdict_of ~declared:[] ~crontab:(Listing.Unreadable "refused") listing);
  check verdict_t "a directory not listed"
    (Cron_removal.Not_checked
       (Cron_removal.Payloads_unread
          { message = "cut"; jobs = [ "old" ]; unnamed = [] }))
    (verdict_of ~declared:[] ~crontab (Cron_payload.Unlisted "cut"));
  check verdict_t "a directory not listed, every job declared"
    (Cron_removal.Not_checked
       (Cron_removal.Payloads_unread
          { message = "cut"; jobs = []; unnamed = [] }))
    (verdict_of ~declared:[ "old" ] ~crontab (Cron_payload.Unlisted "cut"));
  (match
     verdict_of ~wanted_version:old_version ~declared:[] ~crontab listing
   with
  | Cron_removal.Not_checked
      (Cron_removal.Orchestrator_too_old { refusal; jobs = [ "old" ]; _ }) ->
      check bool "the refusal names the floor" true (contains refusal "0.33.0")
  | other ->
      fail ("expected the orchestrator too old, got " ^ show_verdict other));
  check verdict_t "an old orchestrator with nothing to remove is not asked"
    (Cron_removal.Nothing_to_remove { unnamed = [] })
    (verdict_of ~wanted_version:old_version ~declared:[ "old" ] ~crontab listing);
  check verdict_t "no section and no directory is nothing to remove"
    (Cron_removal.Nothing_to_remove { unnamed = [] })
    (verdict_of ~declared:[] ~crontab:Listing.No_section
       Cron_payload.Root_absent)

(* --- Sentences ---

   The section is read from a spool, as the client reads it, so the fixture's
   lines are the ones a sentence could leak: an exec line for each job, and a
   line in the shape an older bondi wrote, carrying a secret in its payload.

   No sentence is handed a line, so the absence checks below are a shape pin
   rather than the proof. The proof is the exact strings: a sentence that grew
   a slot for anything read off the box would no longer equal them. *)

let legacy_secret = "legacy-fixture-secret-not-a-real-key"

let legacy_line =
  Printf.sprintf
    "0 3 * * * /usr/bin/curl -sS -X POST http://localhost:3030/api/v1/run -d \
     '{\"env_vars\":{\"API_SECRET\":\"%s\"}}'"
    legacy_secret

let spool_lines =
  [
    "# BEGIN BONDI CRON";
    Test_helpers.exec_line "nightly-digest";
    legacy_line;
    Test_helpers.exec_line "price-alert";
    Test_helpers.exec_line "kept";
    "# END BONDI CRON";
  ]

let spool =
  Listing.of_read_output
    (Ok
       (String.concat "\n"
          (("BONDI_CRONTAB_CONTENTS" :: spool_lines) @ [ "BONDI_CRONTAB_END" ])))

let candidates : Cron_removal.candidate list =
  [
    { job = "nightly-digest"; files = Cron_removal.Both };
    { job = "price-alert"; files = Cron_removal.No_files };
  ]

let leaks sentence =
  List.exists
    (fun fragment -> contains sentence fragment)
    ([ legacy_secret; "curl"; "docker exec"; Cron_exec_line.exec_marker ]
    @ spool_lines)

let check_no_leak label sentence =
  check bool (label ^ " holds no fixture line") false (leaks sentence)

let test_sentences () =
  let verdict =
    verdict_of ~declared:[ "kept" ] ~crontab:spool
      (payloads (files_of [ "nightly-digest" ]))
  in
  check verdict_t "the spool reads as planned"
    (Cron_removal.Remove { candidates; unnamed = [ 2 ] })
    verdict;
  let listed = Cron_removal.removal_list ~server verdict in
  check (list string) "the removal list"
    [
      "server 203.0.113.9 fires cron jobs bondi.yaml no longer declares for \
       it; removing one takes its crontab line off the box, then its files:";
      "  nightly-digest, with its run and secrets files";
      "  price-alert (its run and secrets files are already gone from the box)";
      "entry 2 of the Bondi crontab section on server 203.0.113.9 could not be \
       read as a job, so it is kept";
    ]
    listed;
  List.iter (check_no_leak "the removal list") listed;
  check string "the question" "remove them? [y/N] " Cron_removal.question;
  let declined = Cron_removal.declined_line ~server candidates in
  check string "declined"
    "removal declined, so server 203.0.113.9 keeps cron jobs nightly-digest \
     and price-alert firing"
    declined;
  check_no_leak "declined" declined;
  let no_terminal = Cron_removal.no_terminal_line ~server candidates in
  check string "no terminal"
    "no terminal to ask at, so nothing was removed from server 203.0.113.9; \
     run at a terminal, setup would remove cron jobs nightly-digest and \
     price-alert"
    no_terminal;
  check_no_leak "no terminal" no_terminal;
  check bool "the no-terminal line says nothing was removed" true
    (contains no_terminal "nothing was removed");
  let not_checked =
    [
      Cron_removal.Crontab_malformed Listing.Begin_without_end;
      Cron_removal.Crontab_unreadable "connection reset";
      Cron_removal.Payloads_unread
        {
          message = "listing cut";
          jobs = [ "nightly-digest"; "price-alert" ];
          unnamed = [];
        };
      Cron_removal.Orchestrator_too_old
        {
          refusal = "the floor is 0.33.0";
          jobs = [ "nightly-digest"; "price-alert" ];
          unnamed = [];
        };
    ]
  in
  List.iter
    (fun reason ->
      let line = Cron_removal.not_checked_line ~server reason in
      check_no_leak "not checked" line;
      check bool "names the server" true (contains line server);
      check bool "says nothing was removed" true
        (contains line "nothing was removed");
      match reason with
      | Cron_removal.Payloads_unread { jobs; _ }
      | Cron_removal.Orchestrator_too_old { jobs; _ } ->
          List.iter
            (fun job -> check bool ("names " ^ job) true (contains line job))
            jobs
      | Cron_removal.Crontab_malformed _
      | Cron_removal.Crontab_unreadable _ ->
          ())
    not_checked;
  check string "an old orchestrator, in full"
    "nothing was removed from server 203.0.113.9, where bondi.yaml no longer \
     declares cron jobs nightly-digest and price-alert: the floor is 0.33.0"
    (Cron_removal.not_checked_line ~server
       (Cron_removal.Orchestrator_too_old
          {
            refusal = "the floor is 0.33.0";
            jobs = [ "nightly-digest"; "price-alert" ];
            unnamed = [];
          }));
  check string "malformed markers, in full"
    "nothing was removed from server 203.0.113.9: which cron jobs it fires \
     could not be read, because a Bondi crontab section opens and the file \
     ends inside it"
    (Cron_removal.not_checked_line ~server
       (Cron_removal.Crontab_malformed Listing.Begin_without_end));
  check string "one candidate is singular"
    "removal declined, so server 203.0.113.9 keeps cron job nightly-digest \
     firing"
    (Cron_removal.declined_line ~server
       [ { job = "nightly-digest"; files = Cron_removal.Both } ])

(* The request is read back by the decoder the box reads it with, so what this
   asserts is what [unschedule] would be handed, not a spelling of it. *)
let test_unschedule_request_names_the_jobs () =
  match
    Bondi_common.Unschedule_document.request_of_yojson
      (Yojson.Safe.from_string
         (Cron_removal.unschedule_request [ "old"; "gone" ]))
  with
  | Error reason -> failf "the box refuses the request: %s" reason
  | Ok request ->
      check (list string) "the jobs, in order" [ "old"; "gone" ]
        request.Bondi_common.Unschedule_document.jobs

let change_t =
  testable
    (fun formatter change ->
      Format.pp_print_string formatter
        (Bondi_client.Setup_changes.closing_line ~server [ change ]))
    ( = )

let answer_of entries =
  Yojson.Safe.to_string
    (`Assoc
       [
         ( "removed",
           `List
             (List.map
                (fun (job, line_removed, files_removed) ->
                  `Assoc
                    [
                      ("job", `String job);
                      ("line_removed", `Bool line_removed);
                      ("files_removed", `Bool files_removed);
                    ])
                entries) );
       ])

(* The closing line says what the box did, per job: line and files, the line
   alone, the files alone, and nothing for a job it found neither of. The four
   arms share one answer, so each is held against the others. *)
let test_removed_of_answer_reports_what_the_box_did () =
  check
    (result (list change_t) string)
    "line and files, line only, files only, neither"
    (Ok
       Bondi_client.Setup_changes.
         [
           Cron_job_removed "both";
           Cron_job_line_removed "line";
           Cron_job_files_removed "files";
         ])
    (Cron_removal.removed_of_answer
       ~requested:[ "both"; "line"; "files"; "neither" ]
       (answer_of
          [
            ("both", true, true);
            ("line", true, false);
            ("files", false, true);
            ("neither", false, false);
          ]))

(* A name the request never carried is not reported, whatever the box says of
   it. The requested one beside it is the affirmative arm. *)
let test_removed_of_answer_ignores_unrequested_names () =
  check
    (result (list change_t) string)
    "only the requested job"
    (Ok [ Bondi_client.Setup_changes.Cron_job_removed "old" ])
    (Cron_removal.removed_of_answer ~requested:[ "old" ]
       (answer_of [ ("old", true, true); ("stranger\nname", true, true) ]))

(* An answer that cannot be read is not "nothing removed": the box may have
   removed everything it was sent. So it is an [Error], and its words carry the
   start of what the box printed, one line and cut, because that is the whole
   diagnosis when the output was not an answer at all. *)
let test_removed_of_answer_refuses_unreadable () =
  let refused label output =
    match Cron_removal.removed_of_answer ~requested:[ "old" ] output with
    | Ok _ -> failf "%s was read as an answer" label
    | Error reason -> reason
  in
  let not_json = refused "not JSON" "bash: line 1:\nnot found" in
  check bool "not JSON says so" true (contains not_json "was not JSON");
  check bool "and quotes the payload on one line" true
    (contains not_json "bash: line 1: not found");
  let not_answer = refused "not an answer" {|{"jobs":["old"]}|} in
  check bool "not an answer says so" true (contains not_answer "was not one");
  check bool "and quotes the payload" true (contains not_answer {|{\"jobs\"|});
  let long = refused "long" (String.make 5000 'x') in
  check bool "a long payload is cut" true (String.length long < 400);
  check bool "and says it was cut" true (contains long "truncated")

(* The preview names a legacy line the way the box's splice does, so a legacy
   line and an exec line for [old] are one candidate and neither is reported
   as kept. *)
let test_legacy_line_is_named_in_the_preview () =
  let verdict =
    verdict_of ~declared:[ "kept" ]
      ~crontab:
        (section
           [
             Listing.Legacy { position = 1; job = "old" };
             Listing.Named "old";
             Listing.Named "kept";
             Listing.Unnamed { position = 4 };
           ])
      (payloads (files_of [ "old"; "kept" ]))
  in
  check verdict_t
    "one candidate covers both lines; only the unreadable one is kept"
    (Cron_removal.Remove
       {
         candidates = [ { job = "old"; files = Cron_removal.Both } ];
         unnamed = [ 4 ];
       })
    verdict

(* FR-2 holds whatever the verdict: the unnamed positions are printed beside
   a verdict that removes nothing. *)
let test_not_checked_still_reports_unnamed () =
  let line =
    "entry 3 of the Bondi crontab section on server 203.0.113.9 could not be \
     read as a job, so it is kept"
  in
  let listed reason =
    Cron_removal.removal_list ~server (Cron_removal.Not_checked reason)
  in
  check (option string) "payloads unread" (Some line)
    (List.nth_opt
       (listed
          (Cron_removal.Payloads_unread
             { message = "cut"; jobs = [ "old" ]; unnamed = [ 3 ] }))
       1);
  check (option string) "orchestrator too old" (Some line)
    (List.nth_opt
       (listed
          (Cron_removal.Orchestrator_too_old
             { refusal = "floor"; jobs = [ "old" ]; unnamed = [ 3 ] }))
       1);
  check int "an unread crontab has no positions to report" 1
    (List.length (listed (Cron_removal.Crontab_unreadable "refused")));
  match
    verdict_of ~wanted_version:old_version ~declared:[]
      ~crontab:
        (section [ Listing.Named "old"; Listing.Unnamed { position = 3 } ])
      (payloads (files_of [ "old" ]))
  with
  | Cron_removal.Not_checked
      (Cron_removal.Orchestrator_too_old { unnamed = [ 3 ]; _ }) ->
      ()
  | other -> fail ("verdict dropped the unnamed entry: " ^ show_verdict other)

(* Only a list that may be removed is put to anyone. *)
let test_to_ask () =
  let candidate = { Cron_removal.job = "old"; files = Cron_removal.Both } in
  let candidates verdict =
    Option.map
      (List.map (fun (c : Cron_removal.candidate) -> c.job))
      (Cron_removal.to_ask verdict)
  in
  check
    (option (list string))
    "remove" (Some [ "old" ])
    (candidates
       (Cron_removal.Remove { candidates = [ candidate ]; unnamed = [] }));
  check
    (option (list string))
    "nothing to remove" None
    (candidates (Cron_removal.Nothing_to_remove { unnamed = [ 1 ] }));
  check
    (option (list string))
    "not checked" None
    (candidates
       (Cron_removal.Not_checked (Cron_removal.Crontab_unreadable "no ssh")))

let () =
  run "Cron_removal"
    [
      ( "verdict",
        [
          test_case "an undeclared named entry is a candidate" `Quick
            test_undeclared_named_entry_is_candidate;
          test_case "a declared job is never a candidate" `Quick
            test_declared_never_candidate;
          test_case "another server's job is not listed" `Quick
            test_other_servers_job_not_listed;
          test_case "a line without files is a candidate" `Quick
            test_line_without_files_is_candidate;
          test_case "files without a line are not" `Quick
            test_files_without_line_not_candidate;
          test_case "unnamed entries are reported, never candidates" `Quick
            test_unnamed_entries_reported_never_candidates;
          test_case "an unread source is not checked" `Quick
            test_unread_sources_not_checked;
          test_case "a legacy line is named in the preview" `Quick
            test_legacy_line_is_named_in_the_preview;
          test_case "a verdict that removes nothing still reports unnamed"
            `Quick test_not_checked_still_reports_unnamed;
        ] );
      ( "to_ask",
        [ test_case "only a removable list is asked" `Quick test_to_ask ] );
      ("sentences", [ test_case "every sentence" `Quick test_sentences ]);
      ( "the removal's request and answer",
        [
          test_case "the request names the jobs" `Quick
            test_unschedule_request_names_the_jobs;
          test_case "the closing line says what the box did" `Quick
            test_removed_of_answer_reports_what_the_box_did;
          test_case "an unrequested name is not reported" `Quick
            test_removed_of_answer_ignores_unrequested_names;
          test_case "an unreadable answer is refused" `Quick
            test_removed_of_answer_refuses_unreadable;
        ] );
    ]
