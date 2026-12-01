type segment = Literal of string | Variable of string
type malformed = Malformed

(* NAME is an environment variable's name: [A-Za-z_][A-Za-z0-9_]*, ASCII only.
   The classes are deliberately this narrow. A template engine might read
   [a.b] as a dotted lookup, and a shell would refuse [X-Y] and [1X] as
   variable names; each of those is malformed here, not a name, so a
   placeholder only ever asks for something [export] could have set. *)
let is_name_start char =
  match char with
  | 'A' .. 'Z'
  | 'a' .. 'z'
  | '_' ->
      true
  | _ -> false

let is_name_char char =
  match char with
  | '0' .. '9' -> true
  | other -> is_name_start other

let is_name text =
  String.length text > 0
  && is_name_start text.[0]
  && String.for_all is_name_char text

(* The first offset at or after [from] whose character [char_holds] is false
   for, or the text's length. *)
let rec skip_while text from char_holds =
  if from < String.length text && char_holds text.[from] then
    skip_while text (from + 1) char_holds
  else from

let rec next_open text from =
  if from + 1 >= String.length text then None
  else if text.[from] = '{' && text.[from + 1] = '{' then Some from
  else next_open text (from + 1)

(* Reads the placeholder whose run of opening braces starts at [opening]: the
   braces, optional spaces, a NAME, optional spaces, and exactly as many
   closing braces as opened. Counting the whole run on each side is what
   refuses [{{X}}}] and [{{{X}}], rather than reading a brace as literal text
   beside a placeholder. *)
let placeholder_at text opening =
  let refused = Error Malformed in
  let name_start = skip_while text opening (Char.equal '{') in
  let opened = name_start - opening in
  let name_from = skip_while text name_start (Char.equal ' ') in
  let name_end = skip_while text name_from is_name_char in
  let name = String.sub text name_from (name_end - name_from) in
  let closing = skip_while text name_end (Char.equal ' ') in
  let after = skip_while text closing (Char.equal '}') in
  match opened with
  | 2
  | 3
    when is_name name && after - closing = opened ->
      Ok (name, after)
  | _ -> refused

let literal_between text first last =
  match last - first with
  | 0 -> []
  | length -> [ Literal (String.sub text first length) ]

let segments text =
  (* [reversed] holds the segments read so far, last first. *)
  let rec from start reversed =
    match next_open text start with
    | None ->
        Ok
          (List.rev_append reversed
             (literal_between text start (String.length text)))
    | Some opening -> (
        match placeholder_at text opening with
        | Error _ as refused -> refused
        | Ok (name, after) ->
            from after
              (Variable name
              :: List.rev_append (literal_between text start opening) reversed))
  in
  match next_open text 0 with
  | None -> Ok [ Literal text ]
  | Some _ -> from 0 []

let is_empty_plain (node : Manifest_yaml.node) =
  match node with
  | Scalar { text = ""; style = Plain; _ } -> true
  | Scalar _
  | Sequence _
  | Mapping _ ->
      false

(* Descends through flow mappings of one entry whose value is a plain empty
   scalar, counting the levels, and answers the plain scalar it ends on. Any
   other node on the way down is not the shape. *)
let rec innermost_key (node : Manifest_yaml.node) levels =
  match node with
  | Mapping { entries = [ (key, value) ]; flow = true; at = _ }
    when is_empty_plain value ->
      innermost_key key (levels + 1)
  | Scalar { text; style = Plain; _ } -> Some (levels, text)
  | Scalar _
  | Sequence _
  | Mapping _ ->
      None

let unquoted_name node =
  match innermost_key node 0 with
  | Some ((2 | 3), name) when is_name name -> Some name
  | Some _
  | None ->
      None

let braces_shaped (node : Manifest_yaml.node) =
  match node with
  | Mapping
      { entries = [ (Mapping { flow = true; _ }, value) ]; flow = true; _ } ->
      is_empty_plain value
  | Mapping _
  | Sequence _
  | Scalar _ ->
      false
