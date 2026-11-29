(** The request the server's [unschedule] subcommand reads on standard input,
    and the answer it writes on standard output.

    The client sends the names of the jobs an operator confirmed for removal,
    and reads back what the box removed for each. Both ends decode, so the
    reading is strict on both: a key added, dropped or misspelled at one end is
    refused at the other rather than read as a job with nothing to say. A
    request carries names only, never a line or a file, so nothing the box holds
    travels in it.

    It lives in the shared library rather than beside the server's body because
    the client library may not depend on the server's. *)

type request = { jobs : string list }
(** The jobs to remove, by name, in the order the operator confirmed them. *)

type removed = {
  job : string;  (** The job, as the request named it. *)
  line_removed : bool;
      (** Whether an entry for the job was in the crontab's Bondi section and
          was taken out. [false] when the section held no entry by that name,
          which is not a refusal: the name was asked for, and nothing fires it.
      *)
  files_removed : bool;
      (** Whether any of the job's run file, its secret environment file or
          their directory was there and was removed. *)
}
(** What the box removed for one job of the request. *)

type answer = { removed : removed list }
(** One {!type-removed} per job of the request, in the request's order. *)

val request_to_yojson : request -> Yojson.Safe.t
(** [request_to_yojson request] is [{"jobs": [...]}]. *)

val request_of_yojson : Yojson.Safe.t -> (request, string) result
(** [request_of_yojson json] decodes a request. It refuses a value that is not
    an object, an object whose keys are not exactly [jobs], and a [jobs] that is
    not a list of strings. The refusal names what was wrong and the keys it
    found, and quotes no value: the caller writes it to a stream an operator
    reads. *)

val answer_to_yojson : answer -> Yojson.Safe.t
(** [answer_to_yojson answer] is
    [{"removed": [{"job": ..., "line_removed": ..., "files_removed": ...}]}]. *)

val answer_of_yojson : Yojson.Safe.t -> (answer, string) result
(** [answer_of_yojson json] decodes an answer, refusing as {!request_of_yojson}
    does: the top level must hold exactly [removed], a list, and each entry
    exactly [job], a string, and [line_removed] and [files_removed], booleans,
    in any order. *)
