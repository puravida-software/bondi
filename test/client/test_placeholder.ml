open Alcotest
module Placeholder = Bondi_client.Placeholder
module Manifest_yaml = Bondi_client.Manifest_yaml

let show_segment (segment : Placeholder.segment) =
  match segment with
  | Literal text -> Printf.sprintf "Literal %S" text
  | Variable name -> Printf.sprintf "Variable %S" name

let show_result
    (result : (Placeholder.segment list, Placeholder.malformed) result) =
  match result with
  | Ok segments ->
      Printf.sprintf "Ok [%s]"
        (String.concat "; " (List.map show_segment segments))
  | Error Malformed -> "Error Malformed"

let result_t = testable (fun ppf r -> Fmt.string ppf (show_result r)) ( = )

let segments_of text expected =
  check result_t
    (Printf.sprintf "segments of %S" text)
    expected
    (Placeholder.segments text)

let test_segments_both_forms () =
  segments_of "{{X}}" (Ok [ Variable "X" ]);
  segments_of "{{{X}}}" (Ok [ Variable "X" ]);
  segments_of "{{ X }}" (Ok [ Variable "X" ]);
  segments_of "{{{ X }}}" (Ok [ Variable "X" ]);
  segments_of "pre-{{X}}-post"
    (Ok [ Literal "pre-"; Variable "X"; Literal "-post" ]);
  segments_of "{{A_1}}{{{_b}}} and {{ C }}"
    (Ok [ Variable "A_1"; Variable "_b"; Literal " and "; Variable "C" ])

let test_segments_malformed () =
  List.iter
    (fun body -> segments_of ("ab " ^ body) (Error Malformed))
    [
      "{{X";
      "{{X}}}";
      "{{{X}}";
      "{{{{X}}}}";
      "{{#X}}";
      "{{&X}}";
      "{{!c}}";
      "{{a.b}}";
      "{{X-Y}}";
      "{{}}";
      "{{ }}";
      "{{1X}}";
      "{{\tX}}";
    ];
  (* A malformed placeholder is refused after a valid one too. *)
  segments_of "{{A}} {{X" (Error Malformed);
  (* The affirmative arm: a text with no "{{" is one literal, lone braces
     included, and so is the empty text. *)
  segments_of "a {b} }} c" (Ok [ Literal "a {b} }} c" ]);
  segments_of "" (Ok [ Literal "" ])

let value_of text =
  match Manifest_yaml.parse text with
  | Ok (Mapping { entries = [ (_, value) ]; _ }) -> value
  | Ok (Scalar _ | Sequence _ | Mapping _) ->
      fail (Printf.sprintf "expected %S to be a one-entry mapping" text)
  | Error { reason; _ } ->
      fail (Printf.sprintf "expected %S to parse, got: %s" text reason)

let only_item node =
  match node with
  | Manifest_yaml.Sequence { items = [ item ]; _ } -> item
  | Scalar _
  | Sequence _
  | Mapping _ ->
      fail "expected a one-item sequence"

let name_of ~what node expected =
  check (option string) what expected (Placeholder.unquoted_name node)

(* The nodes come from the real parser, whose event shapes for these texts are
   pinned in the manifest reader's own suite. *)
let test_unquoted_name () =
  name_of ~what:"b: {{X}}" (value_of "b: {{X}}") (Some "X");
  name_of ~what:"b: {{{X}}}" (value_of "b: {{{X}}}") (Some "X");
  name_of ~what:"b: {{ X }}" (value_of "b: {{ X }}") (Some "X");
  name_of ~what:"a: [ {{X}} ]" (only_item (value_of "a: [ {{X}} ]")) (Some "X");
  name_of ~what:"a real flow mapping {a: b}" (value_of "b: {a: b}") None;
  name_of ~what:"{{a: 1}: 2}" (value_of "b: {{a: 1}: 2}") None;
  name_of ~what:"one level, {X}" (value_of "b: {X}") None;
  name_of ~what:"four levels, {{{{X}}}}" (value_of "b: {{{{X}}}}") None;
  name_of ~what:"a nested key that is not a NAME" (value_of "b: {{a.b}}") None;
  name_of ~what:"a quoted inner key" (value_of "b: {{'X'}}") None;
  name_of ~what:"a plain scalar" (value_of "b: X") None

let braces_shaped_of ~what node expected =
  check bool what expected (Placeholder.braces_shaped node)

(* The wide test accepts any content inside the braces; the narrow one
   [unquoted_name] names only a well-formed NAME, and whatever it names the wide
   test accepts. *)
let test_braces_shaped () =
  List.iter
    (fun (what, text, expected_shaped, expected_name) ->
      let node = value_of ("b: " ^ text) in
      braces_shaped_of ~what node expected_shaped;
      name_of ~what:(what ^ " (unquoted_name)") node expected_name;
      if Option.is_some expected_name then
        braces_shaped_of ~what:(what ^ " (name implies shape)") node true)
    [
      ("{{X}}", "{{X}}", true, Some "X");
      ("{{{X}}}", "{{{X}}}", true, Some "X");
      ("{{X-Y}} has the shape and no name", "{{X-Y}}", true, None);
      ("{{{{X}}}} has the shape and no name", "{{{{X}}}}", true, None);
      ("{{a: 1}: 2} has a value", "{{a: 1}: 2}", false, None);
      ("{X} is one level", "{X}", false, None);
      ("{a: b}", "{a: b}", false, None);
      ("a plain scalar", "X", false, None);
    ]

let () =
  run "Placeholder"
    [
      ( "segments",
        [
          test_case "both forms" `Quick test_segments_both_forms;
          test_case "malformed" `Quick test_segments_malformed;
        ] );
      ( "braces_shaped",
        [ test_case "wide and narrow" `Quick test_braces_shaped ] );
      ("unquoted_name", [ test_case "unquoted name" `Quick test_unquoted_name ]);
    ]
