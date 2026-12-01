(** Filling a parsed manifest's placeholders in from the environment.

    Placeholders are filled in after the YAML is parsed, into the text of the
    string values that hold them, so a value is never read as YAML: whatever
    characters it holds arrive as they were set, and a placeholder that appeared
    only in a comment was never parsed and is never asked for.

    A placeholder is accepted only where it can be filled in as written: inside
    a value written in quotes or as a block, in a field that takes a string
    ({!Text_field}). Anything else is refused before any variable is looked up,
    by {!check_shape}, so a manifest that is wrong in its shape never asks for a
    variable it would not use.

    Pure: the environment is the [lookup] the caller passes in. *)

val check_shape : Manifest_yaml.node -> (unit, Template_error.t) result
(** [check_shape node] refuses the first placeholder, in file order, that could
    not be filled in as written: one without quotes, one in a mapping key, a
    [{{] that is not a placeholder, and any of those in a field that does not
    take a string. [Ok ()] when every placeholder is quoted, well formed and in
    a field that takes a string, and when there are none. *)

val fill :
  lookup:(string -> string option) ->
  Manifest_yaml.node ->
  (Manifest_yaml.node, Template_error.t) result
(** [fill ~lookup node] is [node] with each placeholder replaced by
    [lookup name], byte for byte. A filled value is not searched again for
    placeholders, and it resolves to a string whatever it holds.

    It refuses as {!check_shape} does before calling [lookup] at all. Otherwise
    it is [Error (Missing_variables _)] naming every placeholder [lookup]
    answers [None] for, not only the first. *)
