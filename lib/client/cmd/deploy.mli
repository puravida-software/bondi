(** The [deploy] command: what each configured server is asked to run, and what
    it is asked over.

    The command's own wiring and the decisions it makes before it reaches a
    host. What a version means lives in {!Server_version}, what the box's two
    cron sources say about each other lives in {!Crontab_listing} and
    {!Cron_payload}, how the orchestrator's version is read lives in
    {!Orchestrator_version}, and how a command reaches a box lives in
    {!Remote_exec} — every one of them testable without a server. What is
    exposed here is what a test needs in order to pin this command's own
    decisions against hosts that do not exist: the payload it builds, the gate
    it applies, and the order it does the two in. The reads themselves, the
    bounds they are held to, and the sessions they are made over are this
    module's business and are not exposed. *)

type deploy_cron_job = {
  name : string;
  image : string;
  schedule : Bondi_common.Cron_schedule.t;
  network : string option;
  env_vars : Config_file.string_map option;
  secret_env_vars : Config_file.string_map option;
  registry_user : string option;
  registry_pass : string option;
  alert_sinks : Bondi_common.Alert.sinks option;
  exit_code_severities : Config_file.exit_code_severities option;
}
(** One cron job as the server is told about it.

    Distinct from {!Config_file.cron_job}, which carries the server the job runs
    on: by the time a job is in a payload it has already been filtered to the
    server that payload is going to, so naming the server again would be sending
    a box a field it cannot disagree with. The image carries its tag, which the
    configuration's does not — the tag comes from the command line. *)

type deploy_payload = {
  service_name : string option;
  image : string option;
  port : int option;
  env_vars : Config_file.string_map;
  traefik_domain_name : string option;
  traefik_image : string option;
  traefik_acme_email : string option;
  traefik_acme_ca_server : Bondi_common.Acme_ca_server.t option;
  registry_user : string option;
  registry_pass : string option;
  force_traefik_redeploy : bool option;
  cron_jobs : deploy_cron_job list option;
  deployment_strategy : string option;
  health_timeout : float option;
  poll_interval : float option;
  logs : bool option;
  volumes : Config_file.volumes option;
}
(** Everything one server is asked to converge to, as the orchestrator's
    [deploy] subcommand reads it off its standard input.

    Every field is optional because a deploy is not obliged to name a service: a
    run that deploys cron jobs alone sends a payload whose service half is
    absent, and a box that received one changes nothing about the service it is
    already running.

    [volumes] is [None] both when the service declares none and when it declares
    an empty list, and [None] is not written to the wire at all. A payload for a
    service without mounts is therefore the one an orchestrator that predates
    the field already reads, since that orchestrator refuses a field it does not
    know.

    [traefik_acme_ca_server] is held to the same rule: it is [None] when the
    manifest names no certificate server, and is then not written at all. *)

val payload_for :
  Config_file.t ->
  deployments:(string * string) list ->
  force_traefik_redeploy:bool ->
  Config_file.server ->
  deploy_cron_job list option ->
  (deploy_payload, string) result
(** [payload_for config ~deployments ~force_traefik_redeploy server cron_jobs]
    is what [server] is sent by a run deploying [deployments] (each a name and
    its tag), with [cron_jobs] already filtered to that server.

    The service half is filled only when the service is among [deployments] and
    [server] is one of the service's own; otherwise it is absent and only the
    cron jobs travel. The service's image is composed with its tag as
    {!cron_jobs_for_server} composes a job's, and refused the same way. Exposed
    so a test can pin what reaches the wire from a configuration, through the
    builder the command itself uses. *)

val deploy_cron_job_to_yojson : deploy_cron_job -> Yojson.Safe.t
(** [deploy_cron_job_to_yojson job] is [job] as the orchestrator reads it.

    Exposed so a test can assert what actually goes over the wire for one job,
    field by field, rather than asserting the record it was built from — the
    record is this client's, and the JSON is the contract. *)

val deploy_payload_to_yojson : deploy_payload -> Yojson.Safe.t
(** [deploy_payload_to_yojson payload] is [payload] as the orchestrator reads
    it. Exposed for the same reason {!deploy_cron_job_to_yojson} is. *)

val deploy_payload_of_yojson : Yojson.Safe.t -> (deploy_payload, string) result
(** [deploy_payload_of_yojson json] reads a payload back.

    The client never decodes a payload in production — it only ever writes one.
    It is exposed so a test can round-trip what it encoded and show that the
    fields survive, which is what catches a field renamed on one side of the
    derivation only. *)

val parse_name_tag : string -> (string * string, string) result
(** [parse_name_tag s] splits a command-line [name:tag] into its two halves.

    The split is on the first colon and the rest is the tag. A rest that holds
    another colon is no tag a reference can carry, and is refused when it is
    composed with the target's image, by {!payload_for} or
    {!cron_jobs_for_server}. An empty tag is a refusal rather than a default:
    [latest] is a moving target and deploying one by accident is how a box ends
    up running something nobody chose. *)

val cron_job_to_deploy : Config_file.cron_job -> image:string -> deploy_cron_job
(** [cron_job_to_deploy job ~image] is [job] as the server is told about it,
    with [image] carrying the tag this run was given. *)

val cron_jobs_for_server :
  string ->
  Config_file.cron_job list option ->
  (string * string) list ->
  (deploy_cron_job list option, string) result
(** [cron_jobs_for_server ip_address cron_jobs deployments] is the jobs this run
    sends to the server at [ip_address].

    Two filters, in order: a job whose own server is a different box is not this
    box's to run, and a job this run was given no tag for is not being deployed
    at all. [None] and an empty list are the same thing to a caller and are
    answered as [None], because "this server has no cron jobs in this run" is
    what every later decision asks.

    Each job's image is composed with its tag through
    {!Bondi_common.Image_reference.of_name_and_tag}. A tag that does not make a
    reference is an [Error] naming the target and echoing the composed text,
    which this client prints only to the operator's terminal. *)

val validate_deployments :
  Config_file.t ->
  (string * string) list ->
  ((string * string) list, string) result
(** [validate_deployments config deployments] refuses a [name:tag] naming
    nothing in [config].

    Checked before any server is reached, because a mistyped target is a run
    that would otherwise deploy the targets it did recognise and report the typo
    afterwards. The first unknown name is enough: they are all the same mistake
    at the same keyboard, and the run stops either way. *)

val version_gate :
  read_version:(unit -> (string, string) result) ->
  service_name:string option ->
  traefik_domain_name:string option ->
  volumes:Config_file.volumes option ->
  deploy_cron_job list option ->
  (unit, string) result
(** [version_gate ~read_version ~service_name ~traefik_domain_name ~volumes
     cron_jobs] decides whether one server's orchestrator is new enough for the
    work it is about to be given: the service, domain, [volumes] and [cron_jobs]
    its payload carries.

    Every server is held to a floor, because a deploy reaches a box by running a
    subcommand inside the orchestrator's container and a binary from before
    there were subcommands answers that by ignoring its arguments and starting a
    second server against a port already bound. A server that is also having
    cron jobs written to it is held to the higher floor alone — writing the
    exec-shaped crontab line is the later capability and the release that
    carries it carries the subcommands by construction, so asking the lower
    question as well could only refuse the same box against a number that sends
    the operator to an image which is still going to be refused. A server whose
    payload mounts a volume is held to the volume floor alone, for the same
    reason: it is the highest, and the release that carries it clears the other
    two. An empty list mounts nothing and is held as [None] is. A payload that
    carries a service and no domain is held to the proxy-less floor alone, the
    highest of all, whatever else it carries.

    [read_version] is a parameter rather than something called ahead of the
    decision so that this is a decision made from a value, testable against a
    box that does not exist. It is called once, so a server is read once. *)

val reported_orchestrator_version :
  ?session:Remote_exec.session -> Config_file.server -> (string, string) result
(** [reported_orchestrator_version server] is the reader {!version_gate} is
    handed in production: {!Orchestrator_version.read}, worded as a deploy
    reports a box it could not read.

    A server with no [ssh] block is answered from the configuration before
    anything is spawned, and is told so — nothing about it failed to be read,
    and rendering it with the failures of the network would send an operator
    whose bondi.yaml is missing a block looking in the wrong place. Every other
    refusal says the version could not be read and that no deploy is sent to a
    server whose image has not been seen.

    [session] is the staged key the read is made over, optional so that a caller
    which has not opened one still gets its answer. *)

val cron_divergence_report :
  server:string ->
  read_crontab:(unit -> (string, Remote_exec.failure) result) ->
  read_payloads:(unit -> (string, Remote_exec.failure) result) ->
  deploy_cron_job list option ->
  string list
(** [cron_divergence_report ~server ~read_crontab ~read_payloads cron_jobs] is
    what the box's two cron sources say about each other, as the lines to print.

    Asked only when this server has cron jobs to write, which is why the readers
    are parameters rather than something called ahead of the decision: a
    service-only deploy neither consults the box nor pays for the round trips.
    That scope is deliberate. A deploy that sends no cron jobs reads neither
    source, so it cannot see a job withdrawn from bondi.yaml. [bondi setup]
    reads both on every run and removes such a job, line and files, once an
    operator at a terminal confirms it. [bondi status] reads both too, and
    reports what it finds.

    It answers lines and never a verdict. A divergence changes no exit code and
    stops no deploy: refusing would block the very command that repairs it, and
    would refuse on the strength of a remote read that can itself fail. Each
    reader's outcome is handed to the module that owns it, so a spool the host
    refused stays distinguishable from a host that answered "no section". *)

val deploy_exec_command : string
(** The [docker] argument list that runs the orchestrator's own [deploy]
    subcommand inside the container it runs in.

    [-i] is what keeps this machine's standard input open through to it, which
    is how the payload gets there — the payload is never an argument, because it
    carries registry credentials and environment values and a command line is
    readable by every process on the box. The [docker] is not spelled here: the
    runner supplies it, so no call site can spell it differently. *)

val deploy_outcome :
  ip_address:string ->
  (string, Remote_exec.failure) result ->
  (unit, string) result
(** [deploy_outcome ~ip_address outcome] is what the box at [ip_address]
    answered, as an operator reads it.

    The box's own words are carried rather than replaced. An orchestrator that
    refused says why on its error stream; a container that is not there, a
    daemon that refused, or an image whose binary knows no such subcommand each
    answer in words no orchestrator would have written, and those are exactly
    the words that name the problem.

    What the box wrote on success is not read. The exit code is the verdict, and
    a client that parsed the report would begin refusing deploys that had
    succeeded the first time that report gained a field. *)

val deploy_servers :
  read_version:(Config_file.server -> (string, string) result) ->
  check_volumes:
    (Config_file.server -> string -> (string, Remote_exec.failure) result) ->
  deploy:(Config_file.server -> deploy_payload -> (unit, string) result) ->
  (Config_file.server * deploy_payload) list ->
  (unit, string list) result
(** [deploy_servers ~read_version ~check_volumes ~deploy servers_with_payloads]
    is the whole of what this command does to the servers it was given: every
    one of them is gated, and only then is any one of them deployed to.

    Each server is gated on the payload it is about to be sent — its service and
    domain, its volumes and its cron jobs — so the floor it is held to is the
    floor of what it receives, not of what the configuration declares elsewhere.

    A server whose payload mounts volumes, and whose version passed, is then
    asked whether their host paths exist: [check_volumes] runs
    {!Volume_check.command} on it and {!Volume_check.val-verdict} decides from
    what came back. A missing path, or a check that could not be read, refuses
    the run as a version refusal does, before any server is deployed to. A
    payload that mounts nothing is not checked and pays no round trip.

    A refusal that arrived after the first box had been written to would not be
    a refusal, and the order of those two phases is the only thing that makes it
    one — so the reader, the checker and the deployer are parameters and the
    order is observable without a box to run against.

    Every refusal is reported, and so is every failed deploy: an operator with
    two boxes to upgrade, or two boxes that refused the payload, should learn
    that from one run, and the terminal these lines are printed to shows all of
    them. Every server is still attempted, because a box that has already been
    deployed to is not made better by abandoning the next. *)

val proxyless_blue_green : deploy_payload -> (unit, string) result
(** [proxyless_blue_green payload] refuses a payload whose service declares
    [deployment_strategy: blue-green] and names no domain, naming the service.

    Blue-green switches traffic through the proxy, and without [traefik:] there
    is none to switch, so the orchestrator refuses such a payload too. Asked
    here so the refusal arrives before any server is reached, rather than after
    a session has been opened and a version read. A payload that carries no
    service, or one that names a domain, passes. *)

val proxyless_auto_notice : Config_file.t -> string option
(** [proxyless_auto_notice config] is what this command says when [config]'s
    service declares no [deployment_strategy] and there is no [traefik:] block:
    the orchestrator resolves [auto] to simple there, and the operator is told.
    Decided from the manifest alone, through
    {!Bondi_common.Proxyless_strategy.auto_without_proxy_notice}. [None] when a
    strategy is declared, when [traefik:] is, or when there is no service. *)

val service_notices :
  Config_file.t -> deployments:(string * string) list -> string list
(** [service_notices config ~deployments] is {!proxyless_port_notice} and
    {!proxyless_auto_notice}, in that order, for a run that deploys the service.
    A run whose [deployments] name only cron jobs says neither: it does not
    deploy the service, so the sentences would describe a deploy that is not
    happening. *)

val proxyless_port_notice : Config_file.t -> string option
(** [proxyless_port_notice config] is what this command says when [config]'s
    service declares [port] and there is no [traefik:] block: nothing routes to
    that port and no host port is published, so the value is used for nothing.
    [None] when the service declares no port, when [traefik:] is declared, or
    when there is no service.

    A value for the reason {!deprecation_notices} is one. The deploy still
    proceeds and the port is still sent. *)

val deprecation_notices : Config_file.t -> string list
(** [deprecation_notices config] is what this command says about fields [config]
    declares that Bondi still parses and no longer acts on.

    A value rather than a print inside the command's own body, for the reason
    {!cron_divergence_report} is one: which commands say this is a property of
    the call sites, and [run] reads a file from the working directory and exits,
    so nothing about it can be asked what it would have said. The sentences
    themselves are {!Deprecations}'s; what is decided here is only that this
    command asks, and asks about the configuration it was handed. *)

val cmd : unit Cmdliner.Cmd.t
(** The command as [bondi deploy]. *)
