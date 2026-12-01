(** The manifest's YAML, parsed into a tree that remembers where each node was
    written.

    The library's own readers throw positions away, and a refusal that cannot
    name a line leaves the operator searching the file. This reader walks the
    library's event stream itself and keeps, for every node, the line and column
    it starts at and, for every scalar, the style it was written in -- which is
    what tells a quoted string apart from an unquoted one once both have been
    read.

    It reads exactly what the library's own reader reads: the first document of
    the stream and nothing after its root node. A stream with no document is an
    empty plain scalar, as it is there. Tags and anchors are not kept; the
    conversion to JSON discards both.

    Nothing here resolves a scalar's type. {!to_yaml} hands each scalar back
    with the flags the library reported, and [Yaml.to_json] resolves it, so a
    manifest read through this tree resolves by the same table as one read
    through [Yaml.of_string]. *)

type position = { line : int; column : int }
(** A place in the source text. Both are 1-based, as an editor counts them; the
    library's marks are 0-based and are converted here. *)

(** How a scalar was written. *)
type style =
  | Plain  (** Unquoted. *)
  | Single_quoted  (** Between single quotes. *)
  | Double_quoted  (** Between double quotes. *)
  | Literal  (** A [|] block. *)
  | Folded  (** A [>] block. *)

(** One node of the document. [at] is the position of the node's first
    character: a quote or block indicator is part of the scalar, and an anchor
    or tag written before a node is part of that node. *)
type node =
  | Scalar of {
      text : string;
          (** The scalar's value after YAML's own escapes, quoting and folding.
          *)
      style : style;
      plain_implicit : bool;
          (** The library's flag, kept as reported: it is half of what
              [Yaml.to_json] resolves a scalar's type by. *)
      quoted_implicit : bool;
          (** The library's flag, kept as reported: a scalar with it set
              resolves to a string whatever its text. *)
      at : position;
    }
  | Sequence of { items : node list; flow : bool; at : position }
      (** [flow] is whether it was written in brackets rather than as a block.
      *)
  | Mapping of { entries : (node * node) list; flow : bool; at : position }
      (** Entries in the order written. A key is a node, not a string: an
          unquoted placeholder parses as a mapping whose key is a mapping, and a
          reader that dropped non-scalar keys could not see it. *)

type parse_error = {
  reason : string;
      (** The library's description of the failure, or this reader's. The byte
          and offset the library quotes beside its description are dropped: for
          a reader error the byte is one of the source's own, which may be part
          of a secret. *)
  after : position option;
      (** Where reading stopped: the end of the last event that parsed, since
          the library names no position of its own. A refused alias names the
          alias itself. [None] when nothing parsed. *)
  line_holds_braces : bool;
      (** Whether the source line [after] names holds [{{]. An unquoted
          placeholder followed by more text is a parse error rather than a
          mapping, and this is what lets its message say how to quote it.
          [false] when [after] is [None]. *)
}
(** Why the text could not be read as a manifest. *)

val parse : string -> (node, parse_error) result
(** [parse text] is the first document of [text] as a positioned tree.

    An alias is refused: [Yaml.to_json] refuses one too, and a tree that shared
    a node between two paths would let one substitution land in two places. An
    anchor with no alias is accepted and dropped.

    Pure: the library's parser state is created and consumed inside the call. *)

val position_of : node -> position
(** [position_of node] is where [node] starts in the source, 1-based, whatever
    kind of node it is. For a mapping or sequence it is the opening of the
    collection, not of its first entry.

    Pure. *)

val to_yaml : node -> Yaml.yaml
(** [to_yaml node] is [node] in the library's own representation, for
    [Yaml.to_json].

    Each scalar carries its [style], [plain_implicit] and [quoted_implicit]
    exactly as {!parse} found them, so [Yaml.to_json (to_yaml n)] for [n] parsed
    from [text] equals [Yaml.of_string text]. *)
