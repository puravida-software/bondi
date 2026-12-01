let ( let* ) = Result.bind

let located path at : Template_error.located =
  { path = Text_field.to_string path; at }

let variables segments =
  List.filter_map
    (fun (segment : Placeholder.segment) ->
      match segment with
      | Literal _ -> None
      | Variable name -> Some name)
    segments

let rec holds_placeholder (node : Manifest_yaml.node) =
  match node with
  | Scalar { text; _ } -> (
      match Placeholder.segments text with
      | Ok segments -> (
          match variables segments with
          | [] -> false
          | _ :: _ -> true)
      | Error _ -> true)
  | Sequence { items; _ } -> List.exists holds_placeholder items
  | Mapping { entries; _ } ->
      Placeholder.braces_shaped node
      || List.exists
           (fun (key, value) ->
             holds_placeholder key || holds_placeholder value)
           entries

(* A field that takes no string is refused whatever the placeholder looks like:
   quoting it or correcting its spelling would only lead to this refusal. *)
let check_scalar path ~text ~(style : Manifest_yaml.style) ~at =
  match (Placeholder.segments text, Text_field.accepts path) with
  | Ok segments, accepted -> (
      match (variables segments, accepted) with
      | [], (true | false) -> Ok ()
      | _ :: _, false ->
          Error (Template_error.Not_a_text_field (located path at))
      | name :: _, true -> (
          match style with
          | Plain ->
              Error
                (Template_error.Unquoted_placeholder
                   {
                     name;
                     alone =
                       List.length segments = 1
                       && List.for_all
                            (fun (segment : Placeholder.segment) ->
                              match segment with
                              | Variable _ -> true
                              | Literal _ -> false)
                            segments;
                     where = located path at;
                   })
          | Single_quoted
          | Double_quoted
          | Literal
          | Folded ->
              Ok ()))
  | Error _, false -> Error (Template_error.Not_a_text_field (located path at))
  | Error _, true ->
      (* The scalar's own position, not the offset of the braces inside it:
         that offset counts the text after YAML's escapes and folding, which
         is not a count of source columns. *)
      Error (Template_error.Malformed_placeholder (located path at))

let check_braces path node ~at =
  match Text_field.accepts path with
  | false -> Error (Template_error.Not_a_text_field (located path at))
  | true -> (
      match Placeholder.unquoted_name node with
      | Some name ->
          Error
            (Template_error.Unquoted_placeholder
               { name; alone = true; where = located path at })
      | None -> Error (Template_error.Malformed_placeholder (located path at)))

let rec check_node path (node : Manifest_yaml.node) =
  match node with
  | Scalar { text; style; at; _ } -> check_scalar path ~text ~style ~at
  | Sequence { items; _ } -> check_items path 0 items
  | Mapping { entries; at; _ } -> (
      match Placeholder.braces_shaped node with
      | true -> check_braces path node ~at
      | false -> check_entries path entries)

and check_items path index items =
  match items with
  | [] -> Ok ()
  | item :: rest ->
      let* () = check_node (path @ [ Text_field.Index index ]) item in
      check_items path (index + 1) rest

and check_entries path entries =
  match entries with
  | [] -> Ok ()
  | (key, value) :: rest ->
      let* () = check_entry path key value in
      check_entries path rest

(* A key is refused by the path of the mapping holding it, so the key's own
   text is never printed. A key that is not a scalar and holds no placeholder
   is left alone, and so is its value: the conversion to JSON refuses such a
   key whatever follows it, and nothing under it is filled in. *)
and check_entry path key value =
  match holds_placeholder key with
  | true ->
      Error
        (Template_error.Placeholder_in_key
           (located path (Manifest_yaml.position_of key)))
  | false -> (
      match key with
      | Scalar { text; _ } -> check_node (path @ [ Text_field.Key text ]) value
      | Mapping _
      | Sequence _ ->
          Ok ())

let check_shape node = check_node [] node

(* [missing] is built in reverse, newest first, and reversed once by [fill]. *)
let fill_scalar ~lookup path (node : Manifest_yaml.node) missing =
  match node with
  | Sequence _
  | Mapping _ ->
      (node, missing)
  | Scalar scalar -> (
      match Placeholder.segments scalar.text with
      | Error _ -> (node, missing)
      | Ok segments -> (
          match variables segments with
          | [] -> (node, missing)
          | _ :: _ ->
              let pieces, missing =
                List.fold_left
                  (fun (pieces, missing) (segment : Placeholder.segment) ->
                    match segment with
                    | Literal text -> (text :: pieces, missing)
                    | Variable name -> (
                        match lookup name with
                        | Some value -> (value :: pieces, missing)
                        | None ->
                            (pieces, (name, located path scalar.at) :: missing)))
                  ([], missing) segments
              in
              (* Marked as a quoted string, so the conversion to JSON reads it
                 as text even where a tag before it would have had the text
                 resolved as a number or a boolean. *)
              ( Scalar
                  {
                    scalar with
                    text = String.concat "" (List.rev pieces);
                    quoted_implicit = true;
                  },
                missing )))

let rec fill_node ~lookup path (node : Manifest_yaml.node) missing =
  match node with
  | Scalar _ -> fill_scalar ~lookup path node missing
  | Sequence sequence ->
      let items, missing, _ =
        List.fold_left
          (fun (items, missing, index) item ->
            let item, missing =
              fill_node ~lookup (path @ [ Text_field.Index index ]) item missing
            in
            (item :: items, missing, index + 1))
          ([], missing, 0) sequence.items
      in
      (Sequence { sequence with items = List.rev items }, missing)
  | Mapping mapping ->
      let entries, missing =
        List.fold_left
          (fun (entries, missing) (key, value) ->
            match (key : Manifest_yaml.node) with
            | Scalar { text; _ } ->
                let value, missing =
                  fill_node ~lookup
                    (path @ [ Text_field.Key text ])
                    value missing
                in
                ((key, value) :: entries, missing)
            | Mapping _
            | Sequence _ ->
                ((key, value) :: entries, missing))
          ([], missing) mapping.entries
      in
      (Mapping { mapping with entries = List.rev entries }, missing)

let fill ~lookup node =
  let* () = check_shape node in
  match fill_node ~lookup [] node [] with
  | filled, [] -> Ok filled
  | _, newest :: older -> (
      (* [older] is newest first; the error lists them in file order. *)
      match List.rev older with
      | [] -> Error (Template_error.Missing_variables (newest, []))
      | first :: rest ->
          Error (Template_error.Missing_variables (first, rest @ [ newest ])))
