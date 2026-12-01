module Event = Yaml.Stream.Event
module Mark = Yaml.Stream.Mark

type position = { line : int; column : int }
type style = Plain | Single_quoted | Double_quoted | Literal | Folded

type node =
  | Scalar of {
      text : string;
      style : style;
      plain_implicit : bool;
      quoted_implicit : bool;
      at : position;
    }
  | Sequence of { items : node list; flow : bool; at : position }
  | Mapping of { entries : (node * node) list; flow : bool; at : position }

type parse_error = {
  reason : string;
  after : position option;
  line_holds_braces : bool;
}

let ( let* ) = Result.bind

let position_of_mark (mark : Mark.t) =
  { line = mark.line + 1; column = mark.column + 1 }

let position_of (node : node) =
  match node with
  | Scalar { at; _ }
  | Sequence { at; _ }
  | Mapping { at; _ } ->
      at

(* The byte length of the line break starting at [index], or 0 when none starts
   there. The library counts all five of these as breaks when it numbers lines
   (observed: CR, CRLF, NEL and LS each advance its line), so the line it names
   is found by the same count. *)
let break_length source index =
  let byte offset =
    match index + offset < String.length source with
    | true -> Some source.[index + offset]
    | false -> None
  in
  match (byte 0, byte 1, byte 2) with
  | Some '\r', Some '\n', _ -> 2
  | Some ('\r' | '\n'), _, _ -> 1
  | Some '\xC2', Some '\x85', _ -> 2
  | Some '\xE2', Some '\x80', Some ('\xA8' | '\xA9') -> 3
  | _ -> 0

(* The text of the 1-based [line] of [source], without its break. *)
let source_line source line =
  let length = String.length source in
  let rec scan index current start =
    match index >= length with
    | true -> (
        match current = line with
        | true -> Some (String.sub source start (length - start))
        | false -> None)
    | false -> (
        match break_length source index with
        | 0 -> scan (index + 1) current start
        | width -> (
            match current = line with
            | true -> Some (String.sub source start (index - start))
            | false -> scan (index + width) (current + 1) (index + width)))
  in
  scan 0 1 0

let error_at source reason (mark : Mark.t option) =
  let after = Option.map position_of_mark mark in
  let line_holds_braces =
    match after with
    | None -> false
    | Some { line; column = _ } -> (
        match source_line source line with
        | Some text -> Bondi_common.String_utils.contains ~needle:"{{" text
        | None -> false)
  in
  { reason; after; line_holds_braces }

(* The library's styles carry an [`Any] that only an emitter asks for; a parser
   never reports it. It is refused rather than mapped to a guess, so a library
   that began reporting it would be noticed here. *)
let style_of source mark (style : Yaml.scalar_style) =
  match style with
  | `Plain -> Ok Plain
  | `Single_quoted -> Ok Single_quoted
  | `Double_quoted -> Ok Double_quoted
  | `Literal -> Ok Literal
  | `Folded -> Ok Folded
  | `Any -> Error (error_at source "a scalar of no known style" (Some mark))

let flow_of source mark (style : Yaml.layout_style) =
  match style with
  | `Flow -> Ok true
  | `Block -> Ok false
  | `Any ->
      Error (error_at source "a collection of no known layout" (Some mark))

let unexpected source what (pos : Event.pos) =
  Error (error_at source ("unexpected " ^ what) (Some pos.start_mark))

(* The library wraps libyaml's description of a failure as "error calling
   parser: PROBLEM character BYTE position OFFSET returned: CODE", or without
   the character and position when libyaml gave no description. For a reader
   error BYTE is one of the source's own bytes, read from inside whatever value
   the reader stopped in, so only PROBLEM is kept. A message in any other shape
   is not passed on, because what it quotes is not known. *)
let library_problem message =
  match String.split_on_char ' ' message with
  | "error" :: "calling" :: "parser:" :: rest -> (
      match List.rev rest with
      | _ :: "returned:" :: _ :: "position" :: _ :: "character" :: problem
      | _ :: "returned:" :: problem ->
          String.concat " " (List.rev problem)
      | _ -> "the YAML library failed in a way it did not describe")
  | _ -> "the YAML library failed in a way it did not describe"

(* The library's parser state is a C structure advanced in place by each call;
   [last] is the end of the event before this one, which is all a failure can
   be placed by. *)
let next source parser ~(last : Mark.t option) =
  Yaml.Stream.do_parse parser
  |> Result.map_error (fun (`Msg message) ->
      error_at source (library_problem message) last)

(* A node starting at [event], and the end of the last event it consumed. *)
let rec node source parser ((event : Event.t), (pos : Event.pos)) =
  let at = position_of_mark pos.start_mark in
  match event with
  | Scalar
      { value; style; plain_implicit; quoted_implicit; anchor = _; tag = _ } ->
      let* style = style_of source pos.start_mark style in
      Ok
        ( Scalar { text = value; style; plain_implicit; quoted_implicit; at },
          pos.end_mark )
  | Sequence_start { style; anchor = _; tag = _; implicit = _ } ->
      let* flow = flow_of source pos.start_mark style in
      let* items, last = items source parser ~last:pos.end_mark [] in
      Ok (Sequence { items; flow; at }, last)
  | Mapping_start { style; anchor = _; tag = _; implicit = _ } ->
      let* flow = flow_of source pos.start_mark style in
      let* entries, last = entries source parser ~last:pos.end_mark [] in
      Ok (Mapping { entries; flow; at }, last)
  | Alias { anchor = _ } ->
      Error (error_at source "an alias is not supported" (Some pos.start_mark))
  | Stream_start _ -> unexpected source "start of stream" pos
  | Document_start _ -> unexpected source "start of document" pos
  | Document_end _ -> unexpected source "end of document" pos
  | Mapping_end -> unexpected source "end of mapping" pos
  | Sequence_end -> unexpected source "end of sequence" pos
  | Stream_end -> unexpected source "end of stream" pos
  | Nothing -> unexpected source "empty event" pos

and items source parser ~last acc =
  let* event, pos = next source parser ~last:(Some last) in
  match event with
  | Sequence_end -> Ok (List.rev acc, pos.end_mark)
  | Stream_start _
  | Document_start _
  | Document_end _
  | Mapping_start _
  | Mapping_end
  | Stream_end
  | Scalar _
  | Sequence_start _
  | Alias _
  | Nothing ->
      let* item, last = node source parser (event, pos) in
      items source parser ~last (item :: acc)

and entries source parser ~last acc =
  let* event, pos = next source parser ~last:(Some last) in
  match event with
  | Mapping_end -> Ok (List.rev acc, pos.end_mark)
  | Stream_start _
  | Document_start _
  | Document_end _
  | Mapping_start _
  | Sequence_end
  | Stream_end
  | Scalar _
  | Sequence_start _
  | Alias _
  | Nothing ->
      let* key, last = node source parser (event, pos) in
      let* value_event = next source parser ~last:(Some last) in
      let* value, last = node source parser value_event in
      entries source parser ~last ((key, value) :: acc)

(* The library's reader stops once the first document's root node is read: it
   never asks for the document's end or for a second document. Reading on would
   refuse a manifest that reads today, so this stops at the same place. *)
let parse source =
  let* parser =
    Yaml.Stream.parser source
    |> Result.map_error (fun (`Msg reason) -> error_at source reason None)
  in
  let* event, pos = next source parser ~last:None in
  match event with
  | Stream_start _ -> (
      let* event, pos = next source parser ~last:(Some pos.end_mark) in
      match event with
      | Document_start _ ->
          let* root_event = next source parser ~last:(Some pos.end_mark) in
          let* root, _last = node source parser root_event in
          Ok root
      | Stream_end ->
          Ok
            (Scalar
               {
                 text = "";
                 style = Plain;
                 plain_implicit = true;
                 quoted_implicit = false;
                 at = position_of_mark pos.start_mark;
               })
      | Stream_start _
      | Document_end _
      | Mapping_start _
      | Mapping_end
      | Scalar _
      | Sequence_start _
      | Sequence_end
      | Alias _
      | Nothing ->
          unexpected source "event before the first document" pos)
  | Document_start _
  | Document_end _
  | Mapping_start _
  | Mapping_end
  | Stream_end
  | Scalar _
  | Sequence_start _
  | Sequence_end
  | Alias _
  | Nothing ->
      unexpected source "event before the stream" pos

let yaml_style style : Yaml.scalar_style =
  match style with
  | Plain -> `Plain
  | Single_quoted -> `Single_quoted
  | Double_quoted -> `Double_quoted
  | Literal -> `Literal
  | Folded -> `Folded

let rec to_yaml node : Yaml.yaml =
  match node with
  | Scalar { text; style; plain_implicit; quoted_implicit; at = _ } ->
      `Scalar
        {
          anchor = None;
          tag = None;
          value = text;
          plain_implicit;
          quoted_implicit;
          style = yaml_style style;
        }
  | Sequence { items; flow = _; at = _ } ->
      `A
        {
          s_anchor = None;
          s_tag = None;
          s_implicit = true;
          s_members = List.map to_yaml items;
        }
  | Mapping { entries; flow = _; at = _ } ->
      `O
        {
          m_anchor = None;
          m_tag = None;
          m_implicit = true;
          m_members = List.map (fun (k, v) -> (to_yaml k, to_yaml v)) entries;
        }
