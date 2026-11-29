open Alcotest
module Unschedule_document = Bondi_common.Unschedule_document
module String_utils = Bondi_common.String_utils
module Gen = QCheck2.Gen

(* A name as a job's directory may be called: a letter or a digit first, then
   letters, digits, '.', '_' and '-'. The alphabets are small so a list often
   repeats a name, which the wire must carry as given. *)
let safe_name =
  let open Gen in
  let* first = oneof_list [ 'a'; 'Z'; '7' ] in
  let+ rest =
    string_size ~gen:(oneof_list [ 'b'; 'Q'; '0'; '.'; '_'; '-' ]) (0 -- 6)
  in
  String.make 1 first ^ rest

let request_gen =
  Gen.map
    (fun jobs -> { Unschedule_document.jobs })
    (Gen.list_size (Gen.int_range 0 5) safe_name)

let removed_gen =
  let open Gen in
  let* job = safe_name in
  let* line_removed = bool in
  let+ files_removed = bool in
  { Unschedule_document.job; line_removed; files_removed }

let answer_gen =
  Gen.map
    (fun removed -> { Unschedule_document.removed })
    (Gen.list_size (Gen.int_range 0 5) removed_gen)

let print_request (r : Unschedule_document.request) =
  Yojson.Safe.to_string (Unschedule_document.request_to_yojson r)

let print_answer (a : Unschedule_document.answer) =
  Yojson.Safe.to_string (Unschedule_document.answer_to_yojson a)

(* The round trip goes through the text, as the wire does, so a value the
   encoder writes that the parser would read back differently is caught too.
   It judges the encoder by its own decoder, so on its own it proves only that
   the two agree; [test_wire_spelling] pins the shape both must agree on. *)
let through_text to_yojson of_yojson value =
  of_yojson (Yojson.Safe.from_string (Yojson.Safe.to_string (to_yojson value)))

let test_request_roundtrip =
  QCheck_alcotest.to_alcotest ~speed_level:`Quick
    (QCheck2.Test.make ~count:500 ~name:"a request survives the wire"
       ~print:print_request request_gen (fun request ->
         through_text Unschedule_document.request_to_yojson
           Unschedule_document.request_of_yojson request
         = Ok request))

let test_answer_roundtrip =
  QCheck_alcotest.to_alcotest ~speed_level:`Quick
    (QCheck2.Test.make ~count:500 ~name:"an answer survives the wire"
       ~print:print_answer answer_gen (fun answer ->
         through_text Unschedule_document.answer_to_yojson
           Unschedule_document.answer_of_yojson answer
         = Ok answer))

(* Written out by hand rather than produced by the encoder: these are the bytes
   the other end reads, and an encoder and decoder that moved together to a
   different spelling would still round-trip. *)
let request_text = {|{"jobs":["old","nightly.v2"]}|}

let answer_text =
  {|{"removed":[{"job":"old","line_removed":true,"files_removed":false}]}|}

let test_wire_spelling () =
  check string "a request is written in the spelling the server reads"
    request_text
    (Yojson.Safe.to_string
       (Unschedule_document.request_to_yojson
          { Unschedule_document.jobs = [ "old"; "nightly.v2" ] }));
  check string "an answer is written in the spelling the client reads"
    answer_text
    (Yojson.Safe.to_string
       (Unschedule_document.answer_to_yojson
          {
            Unschedule_document.removed =
              [
                {
                  Unschedule_document.job = "old";
                  line_removed = true;
                  files_removed = false;
                };
              ];
          }));
  match
    Unschedule_document.answer_of_yojson
      (Yojson.Safe.from_string
         {|{"removed":[{"files_removed":true,"job":"x","line_removed":false}]}|})
  with
  | Ok { Unschedule_document.removed = [ entry ] } ->
      check string "the job is read" "x" entry.job;
      check bool "line_removed is read from its own key" false
        entry.line_removed;
      check bool "files_removed is read from its own key" true
        entry.files_removed
  | Ok { Unschedule_document.removed } ->
      failf "one entry was sent and %d were read" (List.length removed)
  | Error reason -> fail ("keys in another order should decode: " ^ reason)

let request_refusal text =
  match
    Unschedule_document.request_of_yojson (Yojson.Safe.from_string text)
  with
  | Ok { Unschedule_document.jobs } ->
      failf "%S should be refused, and decoded %d jobs" text (List.length jobs)
  | Error reason -> reason

let answer_refusal text =
  match Unschedule_document.answer_of_yojson (Yojson.Safe.from_string text) with
  | Ok { Unschedule_document.removed } ->
      failf "%S should be refused, and decoded %d entries" text
        (List.length removed)
  | Error reason -> reason

(* Each refusal names the key it did not expect, so an operator reading it
   knows which end drifted. The affirmative arm is the same document without
   the extra key, which decodes. *)
let test_unknown_field_refused () =
  let reason = request_refusal {|{"jobs":["old"],"force":true}|} in
  check bool
    (Printf.sprintf "the request refusal %S names the extra key" reason)
    true
    (String_utils.contains ~needle:"force" reason);
  check
    (result (list string) string)
    "the same request without it decodes" (Ok [ "old" ])
    (Result.map
       (fun (r : Unschedule_document.request) -> r.jobs)
       (Unschedule_document.request_of_yojson
          (Yojson.Safe.from_string {|{"jobs":["old"]}|})));
  let reason =
    answer_refusal
      {|{"removed":[{"job":"old","line_removed":true,"files_removed":true,"why":"x"}]}|}
  in
  check bool
    (Printf.sprintf "the entry refusal %S names the extra key" reason)
    true
    (String_utils.contains ~needle:"why" reason);
  let reason = answer_refusal {|{"removed":[],"extra":1}|} in
  check bool
    (Printf.sprintf "the answer refusal %S names the extra key" reason)
    true
    (String_utils.contains ~needle:"extra" reason);
  let refused_for refuse (text, needle) =
    let reason = refuse text in
    check bool
      (Printf.sprintf "the refusal %S of %s contains %S" reason text needle)
      true
      (String_utils.contains ~needle reason)
  in
  List.iter
    (refused_for request_refusal)
    [
      ({|{}|}, "expected the keys jobs");
      ({|{"jobs":"old"}|}, "jobs is not a list");
      ({|{"jobs":[1]}|}, "an entry of jobs is not a string");
      ({|{"jobs":[],"jobs":[]}|}, "found: jobs, jobs");
      ({|["old"]|}, "is not a JSON object");
    ];
  List.iter
    (refused_for answer_refusal)
    [
      ( {|{"removed":[{"job":"old","line_removed":true}]}|},
        "expected the keys job, line_removed and files_removed" );
      ( {|{"removed":[{"job":"old","line_removed":"yes","files_removed":true}]}|},
        "line_removed is not a boolean" );
      ({|{"removed":{}}|}, "removed is not a list");
    ]

let () =
  run "Unschedule_document"
    [
      ( "wire",
        [
          test_request_roundtrip;
          test_answer_roundtrip;
          test_case "the wire spelling" `Quick test_wire_spelling;
          test_case "an unknown field is refused" `Quick
            test_unknown_field_refused;
        ] );
    ]
