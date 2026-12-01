(** The placeholder grammar: where a manifest asks for an environment value.

    A placeholder is written inside a string scalar as [{{NAME}}] or
    [{{{NAME}}}]. The two forms mean the same thing: the value is substituted
    exactly as it was set, with nothing escaped. Either form may hold ASCII
    spaces inside its braces, as in [{{ NAME }}]. NAME is an environment
    variable's name: a letter or underscore, then letters, digits and
    underscores.

    Nothing else that opens with [{{] is a placeholder, and none of it is taken
    as literal text either. A section, a comment, an unescaped [&] form, a
    dotted name, a name holding a hyphen, an empty pair of braces, and braces
    that do not close as they opened are each malformed. A string with a stray
    [{{] in it was meant to ask for something, and reading it as literal text
    would deliver the braces where a value was expected.

    The module also recognises what an unquoted placeholder parses into, since
    YAML reads one as a flow mapping rather than as text. *)

(** One piece of a string scalar's text. *)
type segment =
  | Literal of string  (** Text taken as written. It holds no [{{]. *)
  | Variable of string  (** A placeholder, by the NAME it asks for. *)

type malformed =
  | Malformed
      (** The text holds a [{{] that is not a placeholder. Where in the text is
          not said: a position inside a scalar's text counts what YAML's escapes
          and folding left, not source columns, so a caller names the scalar
          instead. *)

val segments : string -> (segment list, malformed) result
(** [segments text] is [text] cut into literal text and placeholders, in order.

    A text holding no [{{] is one [Literal], the empty text included. Otherwise
    no [Literal] is empty: [{{X}}] is [[Variable "X"]] and [pre-{{X}}-post] is
    the variable with the literal on each side.

    [Error] says the text holds a malformed placeholder. A run of more than
    three opening braces, a placeholder closed with more or fewer braces than it
    opened with, and a NAME outside the grammar are each malformed.

    Pure. *)

val unquoted_name : Manifest_yaml.node -> string option
(** [unquoted_name node] is [Some name] when [node] is the shape an unquoted
    placeholder parses into, and [None] for every other node.

    YAML reads [{{X}}] written without quotes as a flow mapping whose only key
    is a flow mapping whose only key is the plain scalar [X], every value a
    plain empty scalar. [{{{X}}}] nests one level deeper, and spaces inside the
    braces give the same shape. Only that shape is recognised: two or three
    levels, one entry at each, every value a plain empty scalar, and the
    innermost key a plain scalar that is a NAME. A real flow mapping such as
    [{a: b}] is not a placeholder, and neither is a nested key that is not a
    NAME, so the name this returns is always safe to print.

    Pure. *)

val braces_shaped : Manifest_yaml.node -> bool
(** [braces_shaped node] is whether [node] has the outline an unquoted
    placeholder parses into, whatever is inside the braces: a flow mapping whose
    only key is a flow mapping and whose only value is a plain empty scalar.
    Nothing written on purpose has that shape, so such a node was meant as a
    placeholder. It is the wide test; [unquoted_name] is the narrow one, and
    every node it names is [braces_shaped].

    Pure. *)
