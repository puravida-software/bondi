(** What a server's Bondi crontab section holds that [bondi.yaml] no longer
    declares for it, and the sentences that report it.

    A job is a candidate for removal when an entry inside the Bondi markers
    names it and the manifest does not declare it for this server. Nothing else
    is: an entry no reader could name is kept and reported by its position, a
    line outside the markers is never read here at all, and a job's files with
    no line firing them fire nothing and are left as they are.

    A candidate is annotated from the payload directory with which of its two
    files the box still holds. A line whose files are already gone is still a
    candidate, because it still fires and fails at every fire.

    When either source was not read, or the orchestrator setup converges to is
    too old to take a job off the box, nothing is a candidate and the verdict
    says why. A source that was not read is never "nothing there".

    Everything a sentence here carries is a server's address, a job's name, an
    entry's position, or the account a transport or a version check gave of its
    own failure. Never a crontab line and never a file's contents: neither
    source hands this module one.

    It performs no I/O. The caller reads both sources and brings them here. *)

(** Which of a candidate's two files the payload directory holds. *)
type files =
  | Both  (** the run file and the secrets file *)
  | Run_only  (** the run file, and no secrets file *)
  | Env_only  (** the secrets file, and no run file *)
  | No_files  (** neither *)

type candidate = { job : string; files : files }
(** A job the section names and the manifest does not declare for the server. *)

(** Why what the server holds could not be established, or could not be acted
    on.

    Each is its own constructor because each sends an operator somewhere
    different, and none of them is a section with nothing to remove. *)
type not_checked =
  | Crontab_malformed of Crontab_listing.malformation
      (** the section's markers do not balance *)
  | Crontab_unreadable of string
      (** the crontab was not read; the transport's account of why *)
  | Payloads_unread of {
      message : string;
      jobs : string list;
      unnamed : int list;
    }
      (** the payload directory was not listed; [message] is the account of why,
          [jobs] the undeclared jobs the section names, which may be none, and
          [unnamed] the positions of the entries no reader could name *)
  | Orchestrator_too_old of {
      refusal : string;
      jobs : string list;
      unnamed : int list;
    }
      (** the version setup converges to has no [unschedule]; [refusal] is
          {!Server_version.removes_cron_jobs}'s sentence, and [jobs] the
          candidates it stopped, at least one; [unnamed] as above *)

(** What may be done about the server's section. *)
type verdict =
  | Nothing_to_remove of { unnamed : int list }
      (** every job the section names is declared; [unnamed] are the positions
          of the entries no reader could name, kept *)
  | Remove of { candidates : candidate list; unnamed : int list }
      (** these may be removed once confirmed, in the section's order; [unnamed]
          as above *)
  | Not_checked of not_checked  (** nothing may be removed, and why *)

val verdict :
  declared:string list ->
  wanted_version:string ->
  crontab:Crontab_listing.t ->
  payloads:Cron_payload.listing ->
  verdict
(** [verdict ~declared ~wanted_version ~crontab ~payloads] is what may be
    removed from a server whose section reads [crontab] and whose payload
    directory reads [payloads], when the manifest declares [declared] for it and
    setup converges its orchestrator to [wanted_version].

    The section is judged first, because without it there is nothing to judge:
    {!Crontab_listing.Malformed} and {!Crontab_listing.Unreadable} are
    {!Not_checked}. {!Crontab_listing.No_section} holds no entry, so it is
    judged as an empty section.

    The directory comes next. {!Cron_payload.Unlisted} is {!Not_checked} whether
    or not the section names an undeclared job: the files a removal takes are
    part of the list an operator confirms, and an unread directory is an
    unconfirmable list. {!Cron_payload.Root_absent} is the host answering that
    it holds no file, so every candidate is {!No_files}.

    A section naming no undeclared job is then {!Nothing_to_remove}. Only when
    there is a candidate is [wanted_version] asked whether it can remove one, by
    {!Server_version.removes_cron_jobs}: an orchestrator that will never be
    asked is no reason to report anything. A job named by two entries is one
    candidate. *)

val to_ask : verdict -> candidate list option
(** [to_ask verdict] is the candidates to put to the operator: [Some] for
    {!Remove} alone, in the section's order. For every other verdict there is
    nothing to remove, so nobody is asked. *)

val question : string
(** The question asked once the removal list is printed: [remove them? [y/N]]
    and a space, so the reply is typed beside it. Only an explicit yes removes,
    which the capital [N] says. *)

val removal_list : server:string -> verdict -> string list
(** The lines to print about [server]'s section before anything is asked, in the
    order to print them.

    {!Remove} is a heading, a line per candidate saying which of its files go
    with it, then a line for the entries no reader could name, if any.
    {!Nothing_to_remove} is that last line alone, or nothing at all.
    {!Not_checked} is {!not_checked_line}'s one sentence, so a caller printing
    this list has printed every verdict's account, followed by that last line
    when the section was read and held entries nobody could name. *)

val declined_line : server:string -> candidate list -> string
(** What is said when the operator answers anything but yes: the candidates
    named, and that they stay on [server] and keep firing. *)

val no_terminal_line : server:string -> candidate list -> string
(** What is said when there is no terminal to ask at: that nothing was removed
    from [server], the candidates that would have been, and that a run at a
    terminal is what removes them. *)

val not_checked_line : server:string -> not_checked -> string
(** Why nothing was removed from [server], naming the undeclared jobs where they
    are known. *)

val unschedule_command : string
(** What follows [docker] to run the orchestrator's [unschedule] with its
    request on standard input:
    [exec -i bondi-orchestrator bondi-server unschedule]. The names travel on
    standard input rather than in the command, as a deploy's payload does. *)

val unschedule_request : string list -> string
(** [unschedule_request jobs] is the request [unschedule] reads, naming [jobs]
    in the order given. *)

val removed_of_answer :
  requested:string list -> string -> (Setup_changes.change list, string) result
(** [removed_of_answer ~requested output] is what [unschedule]'s answer says it
    did, as the changes to report, in the answer's order.

    A job answered with its line and its files removed is
    {!Setup_changes.Cron_job_removed}; with the line alone,
    {!Setup_changes.Cron_job_line_removed}; with files alone, whose line was
    already gone, {!Setup_changes.Cron_job_files_removed}. A job answered with
    neither is no change: nothing fired it and nothing was left of it.

    An answer entry whose job is not among [requested] is dropped. Those are the
    names the operator confirmed, so a name the box adds is never reported.

    [Error] when [output] is not JSON or not an answer. The refusal says which
    and carries [output] on one line, cut to about 200 bytes: the schema holds
    names and booleans, so what is not one is the box saying something else, and
    that is what an operator needs to read. *)
