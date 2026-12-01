type located = { path : string; at : Manifest_yaml.position }

type t =
  | Yaml_parse of Manifest_yaml.parse_error
  | Unquoted_placeholder of { name : string; alone : bool; where : located }
  | Placeholder_in_key of located
  | Malformed_placeholder of located
  | Not_a_text_field of located
  | Missing_variables of (string * located) * (string * located) list

let where { path; at = { line; column } } =
  let field =
    match path with
    | "" -> "the top level"
    | path -> path
  in
  Printf.sprintf "%s, line %d, column %d" field line column

let quoting_hint =
  " That line holds \"{{\": a placeholder goes inside a quoted value, as in \
   \"{{NAME}}\"."

let parse_message
    ({ reason; after; line_holds_braces } : Manifest_yaml.parse_error) =
  let stopped =
    match after with
    | None -> ""
    | Some { line; column } ->
        Printf.sprintf " Reading stopped at line %d, column %d." line column
  in
  let hint =
    match line_holds_braces with
    | true -> quoting_hint
    | false -> ""
  in
  Printf.sprintf "bondi.yaml is not valid YAML: %s.%s%s" reason stopped hint

let message error =
  match error with
  | Yaml_parse parse_error -> parse_message parse_error
  | Unquoted_placeholder { name; alone = true; where = located } ->
      Printf.sprintf
        "%s: the placeholder for %s is not in quotes, so YAML does not read it \
         as text. Write it in quotes, as \"{{%s}}\"."
        (where located) name name
  | Unquoted_placeholder { name; alone = false; where = located } ->
      Printf.sprintf
        "%s: the placeholder for %s is not in quotes, so YAML does not read it \
         as text. Write the whole value in quotes, with the placeholder as \
         \"{{%s}}\" inside it."
        (where located) name name
  | Placeholder_in_key located ->
      Printf.sprintf
        "%s: a key holds a placeholder. Keys are read as written and never \
         filled in; write the key itself."
        (where located)
  | Malformed_placeholder located ->
      Printf.sprintf
        "%s: the value holds \"{{\" that does not open a placeholder. A \
         placeholder is \"{{NAME}}\" or \"{{{NAME}}}\", where NAME is letters, \
         digits and underscores and does not start with a digit."
        (where located)
  | Not_a_text_field located ->
      Printf.sprintf
        "%s: this is not a field that takes a placeholder (check the spelling)."
        (where located)
  | Missing_variables (first, rest) ->
      String.concat "\n"
        ("bondi.yaml asks for environment variables that are not set. Set them \
          and run again."
        :: List.map
             (fun (name, located) ->
               Printf.sprintf "%s: %s" name (where located))
             (first :: rest))
