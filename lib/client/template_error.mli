(** Why a manifest's placeholders could not be filled in, and the sentence an
    operator reads for it.

    [bondi.yaml] is parsed as YAML first, and placeholders are then filled in
    from the environment, into the string values that were written in quotes or
    as blocks. Every way that can go wrong is a constructor here: text that is
    not YAML, a placeholder written where no value can take it, one that is not
    a placeholder at all, and variables that are not set.

    A refusal names a variable, a field's path and a line and column, and
    nothing else. The values being filled in are often credentials, and the text
    around a placeholder is the operator's own, so neither is ever printed.

    Pure: it reads nothing, prints nothing to any channel and performs no I/O.
*)

type located = {
  path : string;
      (** The field, as {!Text_field.to_string} writes it. The empty string is
          the document's top level. *)
  at : Manifest_yaml.position;  (** Where the offending node starts. *)
}
(** Where in the manifest a refusal points. *)

(** Every refusal the read can make before the configuration is decoded. *)
type t =
  | Yaml_parse of Manifest_yaml.parse_error  (** The text is not YAML. *)
  | Unquoted_placeholder of { name : string; alone : bool; where : located }
      (** A placeholder for [name] written without quotes, which YAML reads as a
          mapping or as plain text rather than as a string to fill in. [alone]
          is whether the value is the placeholder and nothing else; when it is
          not, the whole value is what needs quoting. *)
  | Placeholder_in_key of located
      (** A mapping key holds a placeholder. Keys are taken as written; [path]
          is the mapping holding the key, so the key's own text is not printed.
      *)
  | Malformed_placeholder of located
      (** A value holds [{{] that does not open a placeholder. *)
  | Not_a_text_field of located
      (** A placeholder in a field that does not take a placeholder: a field
          that is not text, or a key that is not a field at all, such as a
          misspelling. *)
  | Missing_variables of (string * located) * (string * located) list
      (** Every placeholder whose variable is not set, by name and place, in the
          order they appear in the file: the first, then the rest. There is
          always at least one. *)

val message : t -> string
(** [message error] is the refusal an operator reads.

    Each refusal is one line, except [Missing_variables], which is a line saying
    what to do followed by one line per placeholder. Lines and columns are
    1-based. No value looked up and no text written in the manifest appears,
    apart from the keys that make up a field's path. *)
