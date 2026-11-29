open Alcotest
module Cron_secrets = Bondi_server.Cron_secrets

let pairs =
  testable
    (fun ppf l ->
      Format.fprintf ppf "%s"
        (String.concat "," (List.map (fun (k, v) -> k ^ "=" ^ v) l)))
    ( = )

let test_file_contents () =
  check string "one KEY=value per line, newline terminated" "A=1\nB=two\n"
    (Cron_secrets.file_contents [ ("A", "1"); ("B", "two") ]);
  check string "no secrets means an empty file, not an absent one" ""
    (Cron_secrets.file_contents [])

let test_roundtrip () =
  let entries = [ ("API_SECRET_KEY", "abc/def+ghi="); ("RUN_ENV", "paper") ] in
  check pairs "survives a round trip" entries
    (Cron_secrets.parse_file (Cron_secrets.file_contents entries))

(* A base64 secret ends in '=' and many tokens contain them. Splitting on every
   '=' would silently truncate the credential to its first segment, and the job
   would fail authenticating with no indication why. *)
let test_value_may_contain_equals () =
  check pairs "only the first = separates"
    [ ("K", "a=b=c") ]
    (Cron_secrets.parse_file "K=a=b=c\n")

let test_parse_skips_junk () =
  check pairs "blank and malformed lines are skipped"
    [ ("A", "1") ]
    (Cron_secrets.parse_file "\nnot-a-pair\nA=1\n\n=novalue\n")

module Env_entry = Bondi_common.Env_entry

(* Known answers written out by hand, not derived from the writer or the reader:
   the round-trip property below runs both halves of the production pair, so a
   writer and reader that agreed on a wrong format would pass it. These pin the
   format itself. *)
let test_file_contents_known_answer () =
  check string "the value is written as is, = and space included" "K=a=b c\n"
    (Cron_secrets.file_contents [ ("K", "a=b c") ])

let test_parse_empty_value () =
  check pairs "an empty value is an entry, not a skipped line"
    [ ("K", "") ]
    (Cron_secrets.parse_file "K=\n")

(* The reader does no unquoting, so a newline in a value is a second record
   once written: this entry would come back as two, the second one a key the
   operator never declared. That is why the entry rule refuses it before
   anything is written, and both halves are pinned here so that relaxing the
   rule shows up beside the reason it exists. *)
let test_probe_entry_is_refused_before_write () =
  (match Env_entry.check ~key:"K" ~value:"a\nB=c" with
  | Ok () -> fail "a value holding a newline must be refused"
  | Error (Env_entry.Invalid_value { key }) ->
      check string "refused under its own key" "K" key
  | Error (Env_entry.Invalid_key key) ->
      failf "the key is valid; refused as a key instead: %S" key);
  check pairs "written anyway, it reads back as two entries"
    [ ("K", "a"); ("B", "c") ]
    (Cron_secrets.parse_file (Cron_secrets.file_contents [ ("K", "a\nB=c") ]))

module Gen = QCheck2.Gen

(* A key the entry rule accepts: 1-16 bytes over 0x20-0xFF, without = or DEL.
   Spaces, quotes and # are in range, so a key is not assumed to look like a
   shell identifier. *)
let key =
  let byte =
    Gen.oneof
      [
        Gen.map Char.chr (Gen.int_range 0x20 0x3C);
        Gen.map Char.chr (Gen.int_range 0x3E 0x7E);
        Gen.map Char.chr (Gen.int_range 0x80 0xFF);
      ]
  in
  Gen.string_size ~gen:byte (Gen.int_range 1 16)

(* A value the entry rule accepts: 0-64 bytes over 0x20-0xFF without DEL. The
   bytes a reader might treat specially -- =, #, both quotes, space -- are drawn
   far more often than chance would give them, and the empty value is drawn on
   its own, so neither is left to luck. *)
let value =
  let byte =
    Gen.oneof_weighted
      [
        (2, Gen.oneof_list [ '='; '#'; '"'; '\''; ' ' ]);
        (3, Gen.map Char.chr (Gen.int_range 0x20 0x7E));
        (1, Gen.map Char.chr (Gen.int_range 0x80 0xFF));
      ]
  in
  Gen.oneof_weighted
    [ (1, Gen.return ""); (9, Gen.string_size ~gen:byte (Gen.int_range 0 64)) ]

(* 0-20 entries, duplicate keys allowed: the file keeps every line in order and
   the reader keeps every line in order, so a duplicate is not collapsed here. *)
let entries =
  Gen.list_size (Gen.int_range 0 20)
    (Gen.oneof
       [
         Gen.pair key value;
         (* A key drawn from a small pool, so that duplicates actually occur. *)
         Gen.pair (Gen.oneof_list [ "K"; "TOKEN"; "#K" ]) value;
       ])

let print_entries xs =
  "["
  ^ String.concat "; "
      (List.map (fun (k, v) -> Printf.sprintf "(%S, %S)" k v) xs)
  ^ "]"

(* Every entry the rule accepts reads back exactly as written. The first
   conjunct keeps the generator honest: an entry it produced that the rule
   refuses would be outside the domain this property claims. The property
   writes and reads with the production pair, so it proves the two agree, not
   that the format is the one documented; the known answers above pin that. *)
let prop_file_round_trips_accepted_entries =
  QCheck_alcotest.to_alcotest ~speed_level:`Quick
    (QCheck2.Test.make ~count:2000
       ~name:"every accepted entry list reads back as written"
       ~print:print_entries entries (fun xs ->
         List.for_all
           (fun (key, value) ->
             match Env_entry.check ~key ~value with
             | Ok () -> true
             | Error (Env_entry.Invalid_key _ | Env_entry.Invalid_value _) ->
                 false)
           xs
         && Cron_secrets.parse_file (Cron_secrets.file_contents xs) = xs))

let test_merge_secret_wins () =
  check (list string) "secret overrides a same-named plain value"
    [ "RUN_ENV=paper"; "TOKEN=real" ]
    (Cron_secrets.merge
       ~plain:[ ("RUN_ENV", "paper"); ("TOKEN", "placeholder") ]
       ~secret:[ ("TOKEN", "real") ])

let test_merge_empty () =
  check (list string) "no secrets leaves plain untouched" [ "A=1" ]
    (Cron_secrets.merge ~plain:[ ("A", "1") ] ~secret:[])

(* The job name arrives in a deploy payload from the network and is placed into
   a path that is written to. A name that escapes its directory must not be
   representable at all. *)
let test_name_validation () =
  List.iter
    (fun n -> check bool n true (Cron_secrets.is_valid_name n))
    [ "canary-paper"; "sotm"; "a"; "job.1"; "job_2" ];
  List.iter
    (fun n -> check bool n false (Cron_secrets.is_valid_name n))
    [ ""; "../etc/passwd"; "a/b"; ".hidden"; "-leading"; "has space"; "a\nb" ]

let test_path_shape () =
  check string "dir" "/etc/bondi/cron/sotm" (Cron_secrets.dir_of "sotm");
  check string "file" "/etc/bondi/cron/sotm/env"
    (Cron_secrets.env_file_of "sotm")

let test_write_refuses_unsafe_name () =
  match
    Cron_secrets.write_env_file ~name:"../../etc/cron.d/evil" [ ("A", "1") ]
  with
  | Ok () -> fail "a traversing name must be refused before any write"
  | Error msg ->
      check bool "explains itself" true
        (Bondi_common.String_utils.contains ~needle:"unsafe" msg)

(* The run payload's file is the job definition the crontab line points at. *)
let test_run_file_path_shape () =
  check string "run file" "/etc/bondi/cron/sotm/run.json"
    (Cron_secrets.run_file_of "sotm")

(* The two files are the job's whole on-disk definition and are written by the
   same deploy step. A run file that landed anywhere but beside the env file
   would be written in one place and looked for in another when cron fired. *)
let test_run_file_is_env_sibling () =
  let env = Cron_secrets.env_file_of "canary-paper" in
  let run = Cron_secrets.run_file_of "canary-paper" in
  check string "same directory" (Filename.dirname env) (Filename.dirname run);
  check bool "and not the same file" true (env <> run)

(* The name check runs before any I/O, which is why the rejection arm needs no
   filesystem. The second assertion is the one that matters for a secret: the
   error names a path and never the payload, because this text is returned to
   whoever ran the subcommand and mailed by cron, and the payload is what the
   file exists to hide. *)
let test_write_run_file_refuses_unsafe_name () =
  match
    Cron_secrets.write_run_file ~name:"../../etc/cron.d/evil"
      (`Assoc [ ("image", `String "ghcr.io/acme/job:sha-deadbeef") ])
  with
  | Ok () -> fail "a traversing name must be refused before any write"
  | Error msg ->
      check bool "explains itself" true
        (Bondi_common.String_utils.contains ~needle:"unsafe" msg);
      check bool "carries no payload" false
        (Bondi_common.String_utils.contains ~needle:"deadbeef" msg)

(* --- A job's files under a root of the test's own --- *)

(* Depth two is all a fixture here makes: the root, one directory per job, and
   the files in it. *)
let rec remove_tree path =
  match Sys.is_directory path with
  | exception Sys_error _ -> ()
  | false -> Sys.remove path
  | true ->
      Array.iter
        (fun entry -> remove_tree (Filename.concat path entry))
        (Sys.readdir path);
      Unix.rmdir path

(* [base] holds [root], so a name that escapes [root] by one [..] lands in a
   directory the test owns and can plant a file in. *)
let with_root body =
  let base = Filename.temp_file "bondi-cron-secrets" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect
    ~finally:(fun () -> remove_tree base)
    (fun () ->
      let root = Filename.concat base "cron" in
      Unix.mkdir root 0o700;
      body ~base ~root)

let plant ~dir files =
  if not (Sys.file_exists dir) then Unix.mkdir dir 0o700;
  List.iter
    (fun (name, contents) ->
      Out_channel.with_open_bin (Filename.concat dir name) (fun oc ->
          Out_channel.output_string oc contents))
    files

let both_files = [ ("run.json", {|{"job":"x"}|}); ("env", "TOKEN=s3cr3t\n") ]
let removal = result bool string
let exists = Sys.file_exists

let test_remove_job_files_removes_dir () =
  with_root @@ fun ~base:_ ~root ->
  let dir = Filename.concat root "nightly" in
  let sibling = Filename.concat root "hourly" in
  plant ~dir both_files;
  plant ~dir:sibling both_files;
  check removal "something was there" (Ok true)
    (Cron_secrets.remove_job_files ~root "nightly");
  check bool "the run file is gone" false
    (exists (Filename.concat dir "run.json"));
  check bool "the env file is gone" false (exists (Filename.concat dir "env"));
  check bool "the directory is gone" false (exists dir);
  check bool "the sibling's run file survives" true
    (exists (Filename.concat sibling "run.json"));
  check bool "the sibling's env file survives" true
    (exists (Filename.concat sibling "env"))

(* Absent, then the same root once the job's files are there: the [Ok false]
   is the directory's absence and not a function that never removes. *)
let test_remove_job_files_absent () =
  with_root @@ fun ~base:_ ~root ->
  check removal "nothing was there" (Ok false)
    (Cron_secrets.remove_job_files ~root "nightly");
  plant ~dir:(Filename.concat root "nightly") both_files;
  check removal "the same name, once it holds files" (Ok true)
    (Cron_secrets.remove_job_files ~root "nightly")

(* An unlink that fails for a reason other than absence is an [Error] naming
   the path, and the files stay. Root bypasses directory permissions, so the
   case is skipped there rather than passing for the wrong reason. *)
let test_remove_job_files_unlink_denied () =
  if Unix.geteuid () = 0 then ()
  else
    with_root @@ fun ~base:_ ~root ->
    let dir = Filename.concat root "nightly" in
    plant ~dir both_files;
    Unix.chmod dir 0o500;
    Fun.protect
      ~finally:(fun () -> Unix.chmod dir 0o700)
      (fun () ->
        match Cron_secrets.remove_job_files ~root "nightly" with
        | Ok answer -> failf "a denied unlink answered Ok %b" answer
        | Error msg ->
            check bool "the error names the run file" true
              (Bondi_common.String_utils.contains ~needle:"run.json" msg);
            check bool "the run file survives" true
              (exists (Filename.concat dir "run.json")))

(* Each unsafe name has a file planted where it would lead, and each survives.
   The affirmative arm is a safe name on the same root, whose files go. *)
let test_remove_job_files_unsafe_name () =
  with_root @@ fun ~base ~root ->
  let escaped = Filename.concat base "x" in
  let hidden = Filename.concat root ".x" in
  plant ~dir:escaped both_files;
  plant ~dir:hidden both_files;
  List.iter
    (fun (name, dir) ->
      (match Cron_secrets.remove_job_files ~root name with
      | Ok answer -> failf "%S must be refused, and answered Ok %b" name answer
      | Error msg ->
          check bool
            (name ^ " is refused as unsafe")
            true
            (Bondi_common.String_utils.contains ~needle:"unsafe" msg));
      check bool
        (name ^ ": the planted run file survives")
        true
        (exists (Filename.concat dir "run.json"));
      check bool
        (name ^ ": the planted env file survives")
        true
        (exists (Filename.concat dir "env")))
    [ ("../x", escaped); (".x", hidden) ];
  plant ~dir:(Filename.concat root "x") both_files;
  check removal "a safe name on the same root is removed" (Ok true)
    (Cron_secrets.remove_job_files ~root "x");
  check bool "and its run file is gone" false
    (exists (Filename.concat (Filename.concat root "x") "run.json"))

let env_file =
  testable
    (fun ppf -> function
      | Cron_secrets.Absent -> Format.fprintf ppf "Absent"
      | Cron_secrets.Present entries ->
          Format.fprintf ppf "Present [%s]"
            (String.concat "," (List.map (fun (k, v) -> k ^ "=" ^ v) entries)))
    ( = )

let read = result env_file string

(* A missing file and an empty one are different answers: the first refuses a
   run and the second is a job with no secrets. A path that is there and will
   not read is neither. *)
let test_read_env_file_absent () =
  with_root @@ fun ~base:_ ~root ->
  check read "a missing directory is Absent" (Ok Cron_secrets.Absent)
    (Cron_secrets.read_env_file ~root "nightly");
  let dir = Filename.concat root "nightly" in
  plant ~dir [ ("run.json", "{}") ];
  check read "a directory without the file is Absent" (Ok Cron_secrets.Absent)
    (Cron_secrets.read_env_file ~root "nightly");
  plant ~dir [ ("env", "") ];
  check read "an empty file is present and holds nothing"
    (Ok (Cron_secrets.Present []))
    (Cron_secrets.read_env_file ~root "nightly");
  plant ~dir [ ("env", "TOKEN=s3cr3t\n") ];
  check read "a file with a secret is present and holds it"
    (Ok (Cron_secrets.Present [ ("TOKEN", "s3cr3t") ]))
    (Cron_secrets.read_env_file ~root "nightly");
  (* A directory where the file should be opens and does not read, as root
     and as anyone else, which a mode-000 file would not. *)
  let hourly = Filename.concat root "hourly" in
  plant ~dir:hourly [];
  Unix.mkdir (Filename.concat hourly "env") 0o700;
  (match Cron_secrets.read_env_file ~root "hourly" with
  | Error msg ->
      check bool "the error names the path" true
        (Bondi_common.String_utils.contains
           ~needle:(Cron_secrets.env_file_under ~root "hourly")
           msg)
  | Ok answer ->
      failf "an unreadable path must be an error, not %a" (pp env_file) answer);
  match Cron_secrets.read_env_file ~root "../cron/nightly" with
  | Error msg ->
      check bool "an unsafe name is refused" true
        (Bondi_common.String_utils.contains ~needle:"unsafe" msg)
  | Ok answer ->
      failf "an unsafe name must be refused, not %a" (pp env_file) answer

let () =
  run "cron_secrets"
    [
      ( "file format",
        [
          test_case "contents" `Quick test_file_contents;
          test_case "round trip" `Quick test_roundtrip;
          test_case "value may contain =" `Quick test_value_may_contain_equals;
          test_case "skips junk" `Quick test_parse_skips_junk;
          test_case "contents, known answer" `Quick
            test_file_contents_known_answer;
          test_case "an empty value is kept" `Quick test_parse_empty_value;
          test_case "a newline entry is refused before it is written" `Quick
            test_probe_entry_is_refused_before_write;
          prop_file_round_trips_accepted_entries;
        ] );
      ( "merge",
        [
          test_case "secret wins" `Quick test_merge_secret_wins;
          test_case "no secrets" `Quick test_merge_empty;
        ] );
      ( "paths",
        [
          test_case "name validation" `Quick test_name_validation;
          test_case "path shape" `Quick test_path_shape;
          test_case "write refuses unsafe name" `Quick
            test_write_refuses_unsafe_name;
          test_case "run file sits in the job's directory" `Quick
            test_run_file_path_shape;
          test_case "run file and env file are siblings" `Quick
            test_run_file_is_env_sibling;
          test_case "write refuses an unsafe name for the run file" `Quick
            test_write_run_file_refuses_unsafe_name;
        ] );
      ( "job files on disk",
        [
          test_case "remove takes both files and the directory" `Quick
            test_remove_job_files_removes_dir;
          test_case "remove of an absent job answers false" `Quick
            test_remove_job_files_absent;
          test_case "remove_job_files reports a denied unlink" `Quick
            test_remove_job_files_unlink_denied;
          test_case "remove refuses an unsafe name before any I/O" `Quick
            test_remove_job_files_unsafe_name;
          test_case "read tells missing from empty from unreadable" `Quick
            test_read_env_file_absent;
        ] );
    ]
