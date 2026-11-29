(* The decoders are written by hand, not derived. The derived decoder with
   [strict = true] refuses an unknown key but not a repeated one: it reads the
   fields it is given and a second copy of a key is silently taken or ignored.
   A repeated key must be refused here, because reading either copy would be
   choosing which of two documents to act on. *)

type request = { jobs : string list }
type removed = { job : string; line_removed : bool; files_removed : bool }
type answer = { removed : removed list }

let ( let* ) = Result.bind

(* The keys found, and never their values: a refusal is written to a stream an
   operator reads, and the keys alone say which end drifted. *)
let keys_found fields = String.concat ", " (List.map fst fields)

let wrong_keys ~what ~expected fields =
  Error
    (Printf.sprintf "%s: expected the keys %s and no others, found: %s" what
       expected (keys_found fields))

let string_of_json ~what = function
  | `String value -> Ok value
  | _ -> Error (what ^ " is not a string")

let bool_of_json ~what = function
  | `Bool value -> Ok value
  | _ -> Error (what ^ " is not a boolean")

(* Every element is decoded, and the first that is refused refuses the list,
   so a list read back is a list that was written whole. *)
let list_of_json ~what decode = function
  | `List items ->
      List.fold_right
        (fun item acc ->
          let* rest = acc in
          let* value = decode item in
          Ok (value :: rest))
        items (Ok [])
  | _ -> Error (what ^ " is not a list")

let request_to_yojson { jobs } : Yojson.Safe.t =
  `Assoc [ ("jobs", `List (List.map (fun job -> `String job) jobs)) ]

(* One key exactly. A repeated [jobs] falls to the last arm with an extra one:
   reading either copy would be choosing which of two requests to act on. *)
let request_of_yojson : Yojson.Safe.t -> (request, string) result = function
  | `Assoc [ ("jobs", jobs) ] ->
      let* jobs =
        list_of_json ~what:"jobs" (string_of_json ~what:"an entry of jobs") jobs
      in
      Ok { jobs }
  | `Assoc fields -> wrong_keys ~what:"the request" ~expected:"jobs" fields
  | _ -> Error "the request is not a JSON object"

let removed_to_yojson { job; line_removed; files_removed } : Yojson.Safe.t =
  `Assoc
    [
      ("job", `String job);
      ("line_removed", `Bool line_removed);
      ("files_removed", `Bool files_removed);
    ]

(* Three keys in any order, because JSON does not order an object's keys; each
   is looked up by name and the count is checked, so a missing, extra or
   repeated key is refused. *)
let removed_of_yojson : Yojson.Safe.t -> (removed, string) result = function
  | `Assoc fields -> (
      let expected = "job, line_removed and files_removed" in
      match
        ( List.length fields,
          List.assoc_opt "job" fields,
          List.assoc_opt "line_removed" fields,
          List.assoc_opt "files_removed" fields )
      with
      | 3, Some job, Some line_removed, Some files_removed ->
          let* job = string_of_json ~what:"job" job in
          let* line_removed = bool_of_json ~what:"line_removed" line_removed in
          let* files_removed =
            bool_of_json ~what:"files_removed" files_removed
          in
          Ok { job; line_removed; files_removed }
      | _, (Some _ | None), (Some _ | None), (Some _ | None) ->
          wrong_keys ~what:"an entry of removed" ~expected fields)
  | _ -> Error "an entry of removed is not a JSON object"

let answer_to_yojson { removed } : Yojson.Safe.t =
  `Assoc [ ("removed", `List (List.map removed_to_yojson removed)) ]

let answer_of_yojson : Yojson.Safe.t -> (answer, string) result = function
  | `Assoc [ ("removed", removed) ] ->
      let* removed = list_of_json ~what:"removed" removed_of_yojson removed in
      Ok { removed }
  | `Assoc fields -> wrong_keys ~what:"the answer" ~expected:"removed" fields
  | _ -> Error "the answer is not a JSON object"
