(** The fields of a manifest a placeholder may fill.

    A substituted value is always a string, so a placeholder belongs only where
    the configuration record decodes a string. The fields that qualify are
    listed here, as data, and every other path is refused: a field added to a
    record later is refused until it is listed, rather than handed a string it
    was never written to decode. A list of the fields that are not strings would
    fail the other way, letting a new numeric field through to a decoder that
    names a type instead of the line.

    Map entries are matched by any key and list entries by any index, so
    [service.env_vars] accepts every variable name and [managed_containers]
    accepts every container. *)

(** One step from the document's root towards a node. *)
type step =
  | Key of string  (** A mapping entry, by its key's text. *)
  | Index of int  (** A sequence entry, 0-based. *)

type path = step list
(** The steps from the root, outermost first. *)

val accepts : path -> bool
(** [accepts path] is whether a placeholder may fill the node at [path].

    Pure. *)

val to_string : path -> string
(** [to_string path] is [path] as a refusal names it: keys joined by [.], each
    index in brackets after the step it indexes, as in
    [cron_jobs[1].secret_env_vars.KEY]. The root is the empty string. *)
