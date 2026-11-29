(** The [unschedule] subcommand's body: take jobs off the box by name.

    A job is on the box as an entry in the crontab's Bondi section and as its
    run file and secret environment file under the cron root. This removes both,
    for the names the request gives and no others: the client sends the list an
    operator confirmed, and the box is re-read here rather than trusted to still
    hold what the client saw. A name the section no longer holds is answered as
    having had no line, and is not a refusal. *)

val unschedule :
  crontab_path:string ->
  spool_dir:string ->
  payload_root:string ->
  string ->
  (Bondi_common.Unschedule_document.answer, Handler_error.t) result
(** [unschedule ~crontab_path ~spool_dir ~payload_root body] decodes [body] as
    an {!Bondi_common.Unschedule_document.request}, checks every name, removes
    the names' entries from the crontab, and then removes their files.

    Production passes {!Crontab.crontab_path}, {!Crontab.crontab_spool_dir} and
    {!Bondi_common.Cron_exec_line.cron_root}; they are parameters so that every
    arm is reachable on files a test made.

    The order is the guarantee. A body that does not decode, and a name
    {!Bondi_common.Cron_job_name.is_safe_path_name} rejects, are refused as
    [Invalid_request] before anything is read or written, so a name that could
    escape the cron root reaches no path. The entries go next, by
    {!Crontab.remove_entries}, which bumps the spool directory so cron re-reads
    the file. Only then do the files go, so no line is ever left firing a job
    whose files are gone. A crontab that cannot be read, does not balance, or
    will not take the write is an [Orchestrator_failure] and removes no file.

    One case is not what that sentence says: the crontab write is a rename, and
    the step after it bumps the spool directory. If that bump fails, the lines
    are already gone but the answer is an [Orchestrator_failure], so the client
    is told the removal failed when cron will in fact stop firing the jobs at
    its next read of the file, and their files are left on the box. Running the
    removal again answers each job as having had no line and removes the files.

    Every name's files are attempted even when one name's removal fails, so one
    directory that holds something Bondi did not write does not leave another
    job's secrets on the box. Any such failure is an [Orchestrator_failure]
    naming the jobs whose lines were removed and the paths that would not go. No
    refusal names a line or a file's contents. *)
