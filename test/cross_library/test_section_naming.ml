open Alcotest
module Listing = Bondi_client.Crontab_listing
module Cron_removal = Bondi_client.Cron_removal
module Crontab = Bondi_server__Crontab

(* The client previews a removal and the box carries it out, each reading the
   same crontab section with its own code. What the operator confirms is only
   what happens if the two name the same lines, so one section holding every
   shape is read by both and the answers are held against each other. *)

let legacy_line job =
  Printf.sprintf
    "0 3 * * * /usr/bin/curl -sS -X POST http://localhost:3030/api/v1/run -d \
     '{\"job\":\"%s\",\"env_vars\":{\"K\":\"v\"}}'"
    job

let nameless_legacy =
  "0 3 * * * /usr/bin/curl -sS -X POST http://localhost:3030/api/v1/run -d \
   '{\"env_vars\":{\"K\":\"v\"}}'"

let section_lines =
  [
    "# BEGIN BONDI CRON";
    Test_helpers.exec_line "both";
    legacy_line "both";
    legacy_line "legacy-only";
    Test_helpers.exec_line "exec-only";
    nameless_legacy;
    "0 4 * * * /usr/local/bin/hand-written";
    "# END BONDI CRON";
    "";
  ]

let test_client_and_server_name_the_same_lines () =
  let listing =
    Listing.of_read_output
      (Ok
         (String.concat "\n"
            (("BONDI_CRONTAB_CONTENTS" :: section_lines)
            @ [ "BONDI_CRONTAB_END" ])))
  in
  let candidates, unnamed =
    match
      Cron_removal.verdict ~declared:[] ~wanted_version:"0.33.0"
        ~crontab:listing ~payloads:Bondi_client.Cron_payload.Root_absent
    with
    | Cron_removal.Remove { candidates; unnamed } ->
        ( List.map (fun (c : Cron_removal.candidate) -> c.job) candidates,
          unnamed )
    | _ -> fail "the fixture section must offer a removal"
  in
  match Crontab.remove_from_bondi_section ~jobs:candidates section_lines with
  | Error reason -> failf "the server refused the fixture: %s" reason
  | Ok (kept, removed) ->
      check (list string) "the server removes the jobs the client names"
        (List.sort String.compare candidates)
        (List.sort String.compare removed);
      let kept_entries =
        List.filter
          (fun line ->
            Bondi_common.Cron_section.is_entry_line line
            && not (Bondi_common.Cron_section.is_marker_line line))
          kept
      in
      check int "and keeps exactly the entries the client reports unnamed"
        (List.length unnamed) (List.length kept_entries);
      check (list string) "which are the two nobody could name"
        [ nameless_legacy; "0 4 * * * /usr/local/bin/hand-written" ]
        kept_entries

let () =
  run "Section naming"
    [
      ( "client and server",
        [
          test_case "one section, one set of named lines" `Quick
            test_client_and_server_name_the_same_lines;
        ] );
    ]
