(** What the outcome of a command run on a configured server over SSH is, and
    how it reads.

    A remote call can fail in ways an operator resolves in different places: the
    box could not be reached, or the box ran the command and it exited non-zero.
    Formatting both into one sentence and returning that sentence loses the
    difference, and a caller cannot recover it by reading the sentence back.
    What this module holds is the outcome as a value, the pure decision that
    produces it, and the one rendering of it into the text operators already
    see. *)

type failure =
  | Not_configured of { server : string }
      (** The server has no [ssh] block, so nothing was attempted. This is a
          source that cannot be consulted rather than an answer that could not
          be understood, and the two send an operator to different places. *)
  | Ssh_not_found of { program : string }
      (** No [ssh] on this machine's PATH, so nothing was spawned. The local
          shell reports a missing command by exiting 127, which is exactly what
          the host's own shell exits when the {i remote} command is missing --
          and one of those readings authorises installing Docker on a box nobody
          asked to change. The question is therefore settled before the spawn
          and answered here, where [ran_on_host] is false. *)
  | Local_failure of { reason : string }
      (** This client could not make the call at all: no temporary directory to
          write the key into, no descriptors left to spawn with. A failure this
          module can describe is a value rather than something a caller
          discovers by catching, and nothing ran on any host. *)
  | Ssh_failed of { code : int; output : string }
      (** ssh could not reach or authenticate to the host: no command ran.
          [output] is what ssh itself printed. *)
  | Command_failed of { code : int; output : string }
      (** The host ran the command and it exited [code]. [output] is what the
          command printed, standard error included. *)
  | Signalled of { signal : int; output : string }
      (** The shell this client spawns to run ssh was killed by [signal].
          Neither a remote death nor the ssh client's own death, both of which
          arrive as exit codes: see {!failure_of_status}. [signal] is OCaml's
          numbering rather than the operating system's, in which SIGTERM is -11.
      *)
  | Stopped of { signal : int; output : string }
      (** That same shell stopped rather than killed, numbered as above. *)
  | Timed_out of { seconds : int; output : string }
      (** The call outlived the bound it was made under, and this client stopped
          waiting after [seconds]. [output] is what the command had printed by
          then, both streams together.

          Its own arm rather than one of the six above, because none of them is
          true of it. [Local_failure] says nothing ran on any host, and here
          something did; [Command_failed] would claim a verdict the host never
          gave; [Signalled] is the shell this client spawns being killed by
          somebody else, which is what this client killing it deliberately is
          not. The difference is load-bearing rather than tidy: a deploy given
          up on may be work still going on the box, and reporting it as a host
          that was never reached sends an operator to re-run something that may
          already be running. *)
  | Agent_unavailable of { program : string }
      (** The configured key needs a passphrase to sign with, and [program] --
          the agent, or the program that loads a key into one -- is not on this
          machine's PATH. Nothing was spawned and nothing ran on any host.

          Settled before the spawn for {!Ssh_not_found}'s reason and not a
          repetition of it: that arm is the client this module runs, this one is
          the pair a passphrase needs, and only a manifest that declares an
          encrypted key can reach it. An operator who has deployed for years
          without either program installed meets it the day they set a
          passphrase, which is why the rendering says why the program was
          wanted. *)
  | Key_passphrase_rejected of { output : string }
      (** The configured passphrase did not unlock the configured key. Nothing
          was dialled: the key would have been offered, accepted, and then
          failed to sign, and the host would have reported that as an
          authorization failure of its own -- which is the misattribution this
          arm exists to stop.

          [output] is what the loading program printed, bounded by {!message}
          like every other payload here. It never contains the passphrase: that
          reaches the loading program down a channel of its own and comes back
          in nothing the program says. *)

val ssh_config : Config_file.server -> (Config_file.server_ssh, failure) result
(** [ssh_config server] is the credentials a remote call needs, or the arm
    saying the configuration does not carry any.

    A server with no [ssh] block is a fact about the configuration, decided once
    and here, so that no runner has to hold an opinion about it and no caller
    has to discover it by catching something. *)

val failure_of_status :
  Unix.process_status -> output:string -> (string, failure) result
(** [failure_of_status status ~output] decides what a finished ssh invocation
    means, from how the process ended and what it printed. Exit 0 is the only
    success and returns [output] exactly as it was collected, untrimmed. Nothing
    here alters the bytes; what collecting them does to them is
    {!command_output}'s to say.

    ssh reserves exit code 255 for its own failures, so a 255 is read as ssh
    never having got as far as running the command. Observed on 2026-09-03
    against OpenSSH_10.5p1 with OpenSSL 3.6.4 on Linux x86_64, with a real sshd
    on 127.0.0.1:2222 as the reachable host: an unroutable address (192.0.2.1,
    RFC 5737 TEST-NET-1) returned 255 after the client's own ConnectTimeout, a
    closed port returned 255, an unauthorised key returned 255, and a reachable
    host running [exit 7] returned 7 rather than 255.

    Three things this decision cannot do, stated so that no caller infers
    coverage it does not have.

    A remote command that itself exits 255 is misclassified as ssh's own
    failure. Measured in the same session: [exit 255] on the reachable host
    arrives as 255, which is what a connection that never opened also arrives
    as. Standard error is merged into [output], so a remote command can print
    text shaped like ssh's own as well; there is no test on the code and no test
    on the output that separates the two. Mitigating and not to be relied on:
    the three remote commands that carry a verdict deliberately always exit 0,
    and nothing this client runs is known to exit 255 on purpose.

    Nothing that happens to ssh, at either end, arrives here as [Signalled]. A
    remote command killed by a signal comes back as an ordinary exit code, 128
    plus the signal number, from the remote shell -- a remote SIGTERM was
    observed as exit 143. The local ssh client killed by SIGTERM was observed on
    2026-09-04, through this module's own spawn against the same sshd, to come
    back as exit 255: ssh handles the signal and leaves by its own door, so a
    client killed locally is indistinguishable from a client that never
    connected.

    What [Signalled] reports is the shell this module spawns to run ssh, killed
    while it waits. An operator's Ctrl-C reaches it because that shell shares
    this process's group. Observed in the same session: signalling the shell
    with SIGTERM produced [Unix.WSIGNALED] while signalling ssh produced
    [Unix.WEXITED 255]. The number carried is OCaml's own -- SIGTERM reaches
    this arm as -11 -- and the rendered text says so, which is what the shapes
    this module replaces also printed. [Stopped] is that shell stopped rather
    than killed; nothing in how this runner reaps asks to be told about a stop,
    so the arm is believed unreachable and exists because the compiler requires
    it and the text it renders is pinned.

    An exit 127 is not on its own the host's report that the remote command is
    missing. The shell this client spawns exits 127 for a command {i it} cannot
    find, and the command it is given is [ssh] -- so an operator with no ssh
    client installed reaches this function with exactly the status a host
    reports a missing Docker with. That reading authorises installing Docker, so
    it is not left to the caller to notice: {!command_output} settles whether
    there is an [ssh] to spawn before spawning and answers [Ssh_not_found],
    which {!ran_on_host} is false of. This function, reached with a status
    alone, still cannot tell the two apart.

    Every code above is a property of that one OpenSSH. The client actually
    invoked is whatever [ssh] is on the operator's PATH, and nothing in the
    configuration pins it. *)

val exited_with : code:int -> failure -> bool
(** [exited_with ~code failure] is whether the host ran the command and it
    exited [code].

    True of [Command_failed] alone, for the reason {!ran_on_host} gives: a code
    carried by any other arm is this machine's or ssh's, not the host's. Two
    setup probes each spelled the guarded [Command_failed] arm and then
    re-listed the remaining constructors after it, which is a match the compiler
    cannot check -- the guarded arm and the catch-all share a constructor. Asked
    of the type instead. *)

val ran_on_host : failure -> bool
(** Whether the host ran the command and this is its answer.

    True of [Command_failed] alone: the other six are the command never having
    been run, so nothing about them is the host's verdict on anything. Callers
    word their reports around that difference -- one sentence sends an operator
    to the host, the other to the network, to this machine, or to [bondi.yaml].
    The policy is one decision, so it is decided here. The most common wording
    around it is {!explain}, which is where the three callers that had each
    spelled out the same sentence now get it; the two whose arms differ by more
    than a noun keep their own wording and take this predicate directly. *)

val explain : subject:string -> failure -> string
(** [explain ~subject failure] is {!message}, prefixed with
    ["<subject> ran on the host and failed: "] when {!ran_on_host}.

    The sentence is the policy's and the noun is the caller's. Four callers were
    each spelling this out around their own {!ran_on_host} test, identical but
    for the noun, so the wording lived in four places while the decision lived
    in one. A caller whose two arms differ by more than the noun -- one that
    routes to different constructors, or words the not-reached arm too -- keeps
    its own and takes {!ran_on_host} directly. *)

val message : failure -> string
(** The operator-facing text for a failure.

    A host that was never reached and a command the host ran and refused read
    differently here, and they are separated by their words rather than by their
    number: ssh reserves 255 for its own failures, so the two arms can carry the
    same code and the sentence is the whole of the difference. The transport arm
    says the host was not reached; the command arm says the command failed. They
    shared one sentence until a deploy went behind it, at which point a box that
    was never reached was telling an operator mid-deploy that their command had
    failed, which sends them to the wrong machine. The distinction is made here
    rather than in each caller that words a report around it, because that is
    how the two came to read alike in the first place.

    Every other format string is byte-identical to what each of the two
    implementations this module replaces printed, which is what lets their
    existing assertions stand as evidence that consolidating them changed
    nothing. Output is trimmed here rather than on the way in, so a caller that
    needs what the host actually said still has it.

    The interpolated output is bounded at 2 KB. It is carried because it is the
    half of a failure worth reading, and bounded because this text is printed to
    a terminal and rendered into reports while its source is unbounded -- a
    failed [docker logs], or the orchestrator's own
    [docker logs --tail 50 ... 2>&1], is megabytes. Past the bound the text ends
    [" ... (truncated, N bytes in all)"], so a reader is told the payload was
    cut rather than left to wonder where it stopped. An output within the bound
    is untouched, which is every assertion in the suite and every failure an
    operator has seen.

    Exposed so that no call site spells the rendering itself: two call sites
    spelling it separately is how they came to render it differently. A caller
    that acts on the kind of failure takes the value; re-deriving the kind by
    parsing this string is the defect this module exists to close. *)

(** Whether a caller wants the command's error stream, or only its answer. *)
type standard_error =
  | Merged_on_failure
      (** Standard output alone on success, output and error together on a
          failure. What every probe wants: setup reads a successful reading by
          shape -- a marker word, a listing line, a file mode -- so a
          "Permanently added ... to the list of known hosts" ahead of it is read
          as the reading. *)
  | Merged_always
      (** Both streams, whatever the status. What the two pass-through printers
          want: [bondi docker logs] and [bondi docker ps] exist to show an
          operator what the container said, and a container says much of it on
          standard error. *)

type session
(** A connection's worth of remote calls against one server, with the private
    key staged once for its lifetime.

    What it holds is what was staged for the server it was opened on, which is
    one of three things: nothing at all, a key file [ssh] can read, or a key
    file whose decrypted form is held by an agent this client raised. The
    options that name an identity and the environment a call is spawned in are
    both derived from that rather than stored beside it, so there is one answer
    to what a session is and not two that could disagree.

    A record with an unconditional key path could describe only the middle one.
    A manifest that declares no key has no path to put in such a field, and a
    key that cannot sign as a file has a socket to carry as well — and both are
    now shapes a manifest may legitimately have.

    The environment is carried here rather than prefixed to the command string.
    A [VAR=value] prefix would be a second quoting surface on a line that is
    already a shell command with a quoted destination and a quoted remote
    command, and the runner is handed an environment by the same call that
    spawns the client, so there is nothing to build.

    Opaque because there is nothing in it a caller has anything to do with: the
    options name a path to key material, and a caller that could read that path
    could copy the key. It is created by {!with_session} and consumed by the
    runners, and a session belongs to the server it was opened on — passing one
    to a call against a different server would hand that host another host's
    key, which the type does not prevent and which no caller has reason to do.
*)

val with_session :
  timeout_seconds:int ->
  Config_file.server ->
  (session -> 'a) ->
  ('a, failure) result
(** [with_session ~timeout_seconds server f] resolves how the server is
    authenticated to, stages whatever that needs, runs [f] with the session, and
    unstages on every path out of [f], including one [f] leaves by raising.

    What is staged is the configuration's to decide and not the caller's. A
    manifest that declares no key stages nothing and imposes no identity, so the
    operator's own ssh configuration is what authenticates. One that declares a
    key which can sign as it stands writes it out and names it, which is what
    has always happened here. One that declares an encrypted key and the secret
    that unlocks it writes the key out, raises an agent for the life of the
    session, loads the key into it and points the client at it — the decrypted
    form exists only inside that process and is written nowhere. An encrypted
    key with nothing to unlock it is answered without staging or dialling
    anything, in the same words the configuration reader refuses it in.

    How long key material is on disk is one decision per server rather than one
    per remote call. A run against a single box makes tens of calls, and a
    staging with each of them is a crash window with each of them; a session is
    the same write-then-delete with one window, held open for as long as the
    caller has questions to ask. The trade is deliberate: fewer windows, and a
    longer one in each.

    The failure arms are the staging's own — no [ssh] block in the
    configuration, no [ssh] on this machine's PATH, nowhere to write the key, no
    agent to raise, a passphrase that did not unlock — and every one of them is
    what each call inside [f] would have answered on its own. Not one of them is
    a host's answer, which is the point: the failure this replaced was a local
    signing fault arriving as the box's authorization error. [f] is not run when
    one of them is returned, so a caller may re-derive its answer without a
    session and be sure nothing was done twice. An exception raised by [f]
    itself is [f]'s own and reaches the caller with its backtrace rather than
    becoming one of those arms.

    [timeout_seconds] is the bound this session is opened at: how long a call
    made over it may take before it is given up on and answered with
    [Timed_out], for a call that names no bound of its own. It is per call and
    not per session: a session is a key's lifetime and a run against a box asks
    tens of questions, so a budget for all of them together would be a number
    nobody could choose.

    Every runner in this module requires its own [timeout_seconds] and is held
    to it ({!command_output} says why), so the only call this number actually
    bounds today is the one {!command_output} makes when it was handed no
    session and opened one here itself. A caller that opens a session and then
    names a bound at every call inside it is passing a number that governs
    nothing, and whether those callers should keep passing one is a question at
    those call sites rather than in this signature. It stays required here so
    that a session cannot be opened without the bound its own calls run under
    being stated.

    Which limit this is: the whole invocation, from the spawn to the last byte
    the command printed. The bounds in {!ssh_options} are the connection's --
    how long ssh waits for a box to accept the connection, and how long it
    tolerates an established one going quiet. A host that accepted the
    connection and is still running the command is inside every one of those and
    outside this one, which is the failure this bound exists for. What this
    bound governs is how long this machine waits. What becomes of the command on
    the far side when the connection it was running over goes away is the host's
    own business -- it may be signalled, it may run to the end -- and nothing
    here can say which. *)

val command_output :
  ?session:session ->
  ?input:string ->
  ?standard_error:standard_error ->
  timeout_seconds:int ->
  command:string ->
  Config_file.server ->
  (string, failure) result
(** [command_output ~timeout_seconds ~command server] runs [command] on [server]
    through a shell and collects what it printed, as the outcome rather than as
    a sentence.

    Standard error is merged into the output when the command failed, so a
    failure is reported with whatever it said about why rather than with an exit
    code alone. A command that succeeded is answered with its standard output
    alone: the host answered the question it was asked, and the warnings ssh and
    sudo print alongside that answer -- a host key accepted for the first time,
    a hostname that does not resolve -- are not part of it. Callers read these
    outputs by shape, so a warning ahead of the reading would be read as the
    reading.

    [standard_error] is where a caller says otherwise, and there are exactly two
    that do. [bondi docker logs] and [bondi docker ps] are pass-through
    printers: what they exist to show is what the command said, and a container
    says much of it on its error stream, so they pass [Merged_always]. Every
    other caller is a probe read by shape and takes the default.

    Both streams are drained together, and together with the write of [input]
    when there is one. A runner that finishes with one of the three before it
    starts the next hangs on any command that fills a pipe nobody is reading --
    64 KB on Linux, which [docker logs] passes without trying and which a deploy
    payload passes in the other direction.

    A final line the command left unterminated arrives with a newline that the
    command did not print, which is what the line-at-a-time read this replaced
    also did. Nothing else about the bytes is changed, and nothing is trimmed.

    The runner is not re-entrant. It changes this process's SIGPIPE disposition
    for the duration of the call and restores it afterwards, and that setting
    belongs to the whole process rather than to a call: two calls in flight at
    once would restore each other's. Every remote call this client makes is
    serial -- the servers are walked with [List.map] -- so there is never a
    second one in flight; a caller that runs these concurrently has to make the
    disposition its own problem rather than this module's.

    [input] is fed to the command's standard input. It is optional because a
    command that is not fed is a different call, not a call with an empty
    payload: nothing is written and the command reaches end of input at once.
    Feeding it here rather than embedding it in the command keeps a payload that
    carries credentials out of argv on both machines, and it is the reason there
    is one runner instead of a second one for callers that have something to
    send. How big it is, is not a caller's problem: the command's output is
    drained while the write is in flight, so a payload past the pipe buffer and
    a command that answers while it is still reading are both ordinary.

    [timeout_seconds] is the bound this call is held to, whether it carries a
    session or not. A call without one opens a session at this number; a call
    with one is held to this number and not to the session's, because what a
    session contributes to a call made over it is the key and not the clock. A
    read that asks for a minute inside a session a deploy opened for half an
    hour is asking for a minute, and a session that overrode it would hold a
    read of a box that has stopped answering to the deploy's whole budget --
    which is the wait the bound exists to end, and it would make the number
    written at the call a knob wired to nothing. It is required so that no call
    site can be written without saying what it is prepared to wait for. The
    bound is read in one place, off the session the run is made over, which is
    stamped with this number before the run.

    [session] is the staged key this call is made over. A call given one makes
    no key of its own and leaves none behind; a call without one opens a session
    for its own duration, which is what every call did before there were
    sessions. It is optional because it is an amortisation and not a change of
    meaning: the same command, against the same host, with the same outcome.

    A server with no [ssh] block is a source that cannot be consulted, not an
    error to raise: the result says so and the caller decides what that means.
    So are the two failures that belong to this machine rather than to a host --
    no [ssh] on PATH ([Ssh_not_found], settled before the spawn so that a local
    shell's exit 127 is never read as the host's) and nowhere to write the key
    or nothing left to spawn with ([Local_failure]). Nothing on this path raises
    for a case it can name. *)

val docker_command_output :
  ?session:session ->
  ?input:string ->
  ?standard_error:standard_error ->
  timeout_seconds:int ->
  command:string ->
  Config_file.server ->
  (string, failure) result
(** [docker_command_output ~timeout_seconds ~command server] runs
    [docker command] on the server, as {!command_output} otherwise.

    The [docker] is supplied here rather than by each caller so no call site can
    spell it differently. *)

val command_output_text :
  ?session:session ->
  ?input:string ->
  ?standard_error:standard_error ->
  timeout_seconds:int ->
  command:string ->
  Config_file.server ->
  (string, string) result
(** As {!command_output}, with the failure already rendered by {!message}. *)

val docker_command_output_text :
  ?session:session ->
  ?input:string ->
  ?standard_error:standard_error ->
  timeout_seconds:int ->
  command:string ->
  Config_file.server ->
  (string, string) result
(** As {!docker_command_output}, with the failure already rendered by
    {!message}.

    This pair is for a caller that only reports the text. A caller that acts on
    the kind of failure takes the value instead; re-deriving the kind by parsing
    this string is the defect this module exists to close. They exist so that no
    call site spells the rendering itself, which is how the two implementations
    consolidated here came to render it differently. *)

val ssh_options : string list
(** The options every remote call is made with.

    Two of them refuse to wait on a prompt. That was once justified by there
    being nobody here who could answer one, and that is no longer true: a key
    which needs a passphrase is unlocked by a helper this client writes, and a
    helper is exactly such an attendant. It stays for the half of the claim that
    survives. The attendant answers the program that loads a key into an agent,
    which runs before any of this and on this machine; what [ssh] itself would
    prompt for over these options is a password for the remote account and a
    decision about an unknown host key, and there is still nobody to answer
    either. A prompt is a wait with no deadline, so an unattended one costs the
    whole invocation.

    It is also what an operator who declares no key is held to. Their own
    identity has to be usable without being asked for anything -- an agent that
    already holds it, or a key with no passphrase on it -- because this client
    will not stop to ask, and a configuration that would have prompted fails
    here instead.

    The rest bound the network. A host that refuses a connection answers at
    once; one that accepts it and then drops the packets answers never, and
    [ssh] has no deadline of its own. Both commands that read a host print a
    report at the end of their work, so an unbounded read loses the report on
    exactly the failure it exists to describe -- and the keepalive is the half a
    connect timeout cannot reach, a session established and then gone quiet.

    These bound the connection and say nothing about the command: a host that
    accepted the connection and is still working is inside all of them. How long
    that may go on is the [timeout_seconds] the call names, which is the whole
    invocation.

    Exposed so the bounds can be asserted on. Every remote call this client
    makes goes through {!with_session}, so there is no second place that could
    spell them differently; the assertions are what keeps it that way. They are
    a property of the client, not of any one call site. *)

val multiplex_options : unit -> string list
(** SSH options that reuse one connection across many commands.

    [bondi setup] issues 31 separate ssh invocations; measured on 2026-09-02 a
    cold connection costs 2.48s and a multiplexed one 0.39s, so this is the
    difference between roughly 77 seconds of handshake per setup and roughly 15.

    The control socket is created in a private mode-700 directory named after
    the calling process. Anyone able to open that socket can multiplex onto the
    connection it holds, which is root on a deploy box; on the runner fleet all
    agents share one uid, so a predictable path in a shared /tmp would let one
    repo's job ride another's deployment connection.

    Inside that directory the socket is named per connection rather than per
    process, through the token [ssh] expands. One name for the whole process is
    one connection for every server the process talks to: a manifest carries
    several servers, every command loops them inside one process and well inside
    [ControlPersist], and the second server's command would then run down the
    first server's connection -- past the identity, the [IdentitiesOnly=yes] and
    the agent that were each chosen for the second.

    Not folded into {!ssh_options} because the two cost different things to
    take. The shared options are a constant; this is a function because the
    first call creates the control directory, and folding them together would
    give every reader of the connection bounds that side effect -- including a
    caller, or a test, that wants only to know what the bounds are. *)

val with_temp_key : string -> (string -> 'a) -> 'a
(** [with_temp_key contents f] writes the staged key to a mode-600 temporary
    file, calls [f] with its path, and removes it on every path out including an
    exception from [f], whose fault reaches the caller rather than the
    cleanup's.

    The bytes are {!Private_key.staged}'s, not this module's: its unwrap is
    {!Private_key.decode}'s, and it restores the final newline OpenSSH needs and
    an exported variable loses. This module only writes them. A key is carried
    in the configuration either base64-encoded or verbatim, and the classifier
    must read the same bytes this writes: a second unwrap here is a second
    answer to what the operator declared, and the one that decides whether a key
    needs a passphrase would not be the one that reaches disk.

    Key material must not outlive the call that needs it, and a second
    implementation of the write-then-delete is a second place a copy can be left
    behind -- which is why there is one here and none anywhere else. Inside this
    module it has exactly one caller, {!with_session}, on the two arms of the
    resolution that have a key to stage; a session is where the question of how
    long key material is on disk is settled, and a manifest that declares none
    never reaches this at all.

    What is written is what the manifest declared, unchanged. An encrypted key
    stays encrypted at rest here: nothing in this client decrypts one, and the
    decrypted form of a key that needs a passphrase exists only inside the agent
    {!with_session} raises.

    It stays exposed so that the write, its mode and its removal can be asserted
    on directly. No caller outside this module needs it: a key reaches disk
    through a session or not at all. *)

val with_public_half : key_path:string -> string -> (unit -> 'a) -> 'a
(** [with_public_half ~key_path contents f] writes [contents] to the file [ssh]
    looks for the public half of [key_path] in, calls [f], and removes it on
    every path out including an exception from [f].

    The name is derived from [key_path] rather than chosen, because [ssh] looks
    under one name and no other. The removal is the same write-then-delete
    {!with_temp_key} performs, for the same reason: what a session puts beside a
    staged key must not outlive the session either.

    Wanted because an encrypted container that is not OpenSSH's -- a traditional
    PEM, a PKCS#8 -- keeps its public half inside the encryption. [ssh] cannot
    read one off the staged file and, under [BatchMode], cannot ask for the
    passphrase that would let it; named with [IdentitiesOnly=yes] the identity
    is then skipped and the agent holding the decrypted key is never consulted.
    The contents come from {!Ssh_agent.public_half}, which is the only thing on
    the machine that can answer at that moment.

    This is not key material. It is written at the same mode as the key beside
    it because nothing here needs a second answer to how a session's files are
    made.

    Exposed for the same reason {!with_temp_key} is: the write and its removal
    are assertable only from outside. No caller outside this module needs it. *)
