(** Whether a person at a terminal said yes, asked once.

    Public, and a module of its own, because setup asks before it removes a cron
    job and the reading of the reply is the decision: it is pure, and tested
    here apart from the terminal it is read off.

    Only standard input being a terminal counts as someone there to ask. A pipe
    is not, whatever it carries, so [yes | bondi setup] is no terminal and
    removes nothing. There is no flag and no setting that answers in a person's
    place. *)

(** What the question got. *)
type answer =
  | Confirmed  (** an explicit yes *)
  | Declined  (** any other line, or end of input *)
  | No_terminal  (** standard input is not a terminal, so nobody was asked *)

val of_reply : string option -> answer
(** [of_reply (Some r)] is [Confirmed] when [r], trimmed and lowercased, is
    ["y"] or ["yes"], and [Declined] for any other line. [of_reply None], end of
    input, is [Declined]. Never [No_terminal]: a reply means someone was asked.
*)

val ask :
  ?is_terminal:bool ->
  ?input:(unit -> string) ->
  ?output:(string -> unit) ->
  question:string ->
  unit ->
  answer
(** [No_terminal] when there is no terminal, without printing or reading
    anything. Otherwise prints [question] to standard error as it is given,
    reads one line and answers {!of_reply} of it. The question is not the run's
    report, and a caller redirecting standard output still sees it.

    The three optionals are the seams the decision is tested through, and
    production passes none: [is_terminal] is whether standard input is a
    terminal, [input] reads one line and raises [End_of_file] when there is
    none, and [output] writes the question.

    A hangup ([Sys_error] from the read) is [Declined], like end of input.
    Interrupt (Ctrl-C) while the question waits is [Declined] too: a handler for
    SIGINT is installed for the wait and the previous disposition is restored
    when it ends, so the caller unwinds as for any other answer and its cleanup
    runs. *)
