(* The floor is the first release whose *server* writes exec lines and run
   files, which is not the same as the first release that can execute one.

   0.15.0 -- tag v0.15.0, commit b2fee6c -- carries the [run] subcommand, so a
   generated line fires against it. But its own crontab writer still emits the
   legacy curl shape and it writes no run file at all; that arrived one release
   later, in daa784e. The deploy that rewrites a box's crontab runs on the box,
   so a floor of 0.15.0 accepted a box that answered every cron deploy with 200
   while replacing a legacy line with an identical legacy line. Observed on the
   estate's one box with a crontab: three consecutive deploys reporting success
   and changing nothing, which is the silent failure this gate exists to
   prevent, produced by the gate itself.

   Keeping it correct is the release recipe's job, not a future reader's: the
   justfile refuses to publish a tag that orders below the highest floor, which
   is the unschedule floor further down and sits above this one, so a release
   numbered beneath it fails once at the release instead of refusing every cron
   deploy in the estate.

   Held as a pair as well as a string so the comparison below is numeric: "0.9"
   is newer than "0.16" under string ordering and older under the ordering that
   matters.

   The patch level is not read, because this floor's patch is 0 and every 0.16.x
   therefore carries the writer. That also keeps a suffixed tag such as
   "0.16.0-rc1" readable rather than turning it into a refusal. *)
let minimum_major = 0
let minimum_minor = 16
let minimum_for_exec_lines = "0.16.0"

(* The repository the orchestrator is published under. Anything else is a fork,
   a mirror, or a locally built image; see the .mli for why those are answered
   whole rather than guessed at. *)
let published_image_prefix = Builtin_image.orchestrator_repository ^ ":"

let orchestrator_version_of_image image =
  if Bondi_common.String_utils.starts_with ~prefix:published_image_prefix image
  then
    String.sub image
      (String.length published_image_prefix)
      (String.length image - String.length published_image_prefix)
  else image

(* A listing's image column is the reference the container was created from only
   while that reference still names the container's image; once a pull has moved
   the tag it is the image id cut to twelve hex digits. That is a name for no
   release, and reading it as a version would put a hex id in a sentence that
   compares versions. A reference always carries a repository, which is where
   its separators are, so a column with none is the id. *)
let version_of_listed_image image =
  if String.contains image ':' || String.contains image '/' then
    Some (orchestrator_version_of_image image)
  else None

(* Only the first two components are read, for the reason the constants above
   give. A component that is not a number leaves the version with no ordering in
   it at all, which is a refusal rather than a pass. *)
let ordering_of_version version =
  match String.split_on_char '.' version with
  | major :: minor :: _ -> (
      match (int_of_string_opt major, int_of_string_opt minor) with
      | Some major, Some minor -> Some (major, minor)
      | Some _, None
      | None, Some _
      | None, None ->
          None)
  | []
  | [ _ ] ->
      None

(* The one comparison every floor is decided by, so no two can drift apart
   on what happens exactly at the boundary. *)
let ordering_reaches ~floor_major ~floor_minor (major, minor) =
  major > floor_major || (major = floor_major && minor >= floor_minor)

(* Where the version a gate is decided against came from, which the refusal
   must say truthfully: a version read from the box is what the server is
   running, while one the manifest asks for is only what bondi.yaml asks for. *)
type reading = Running | Asked_for

(* The one shape every floor's refusal takes. [because] names what the command
   does that needs the floor; [unreadable_note] is any extra said only when the
   version could not be read (None for none); [consequence] is what an older
   server does; [retry] ends the advice; [reading] says where [version] came
   from. Only these vary, so the wordings cannot drift apart. *)
let gate ?(reading = Running) ~floor_major ~floor_minor ~minimum ~because
    ~unreadable_note ~consequence ~retry version =
  match ordering_of_version version with
  | None ->
      let unreadable_note = Option.value unreadable_note ~default:"" in
      let origin, source =
        match reading with
        | Running ->
            ("an orchestrator version from the server", "The server is running")
        | Asked_for ->
            ("a version from bondi_server.version", "bondi.yaml asks for")
      in
      Error
        (Printf.sprintf
           "could not read %s; bondi-server %s or later is required, because \
            %s%s. %s: %s. Set bondi_server.version in bondi.yaml to %s or \
            later, run bondi setup, then %s."
           origin minimum because unreadable_note source (String.trim version)
           minimum retry)
  | Some ordering ->
      if ordering_reaches ~floor_major ~floor_minor ordering then Ok ()
      else
        let lead =
          match reading with
          | Running -> "the server is running"
          | Asked_for -> "bondi.yaml asks for"
        in
        Error
          (Printf.sprintf
             "%s bondi-server %s, but %s, which requires %s or later. %s Set \
              bondi_server.version in bondi.yaml to %s or later, run bondi \
              setup, then %s."
             lead version because minimum consequence minimum retry)

let writes_exec_lines version =
  gate ~floor_major:minimum_major ~floor_minor:minimum_minor
    ~minimum:minimum_for_exec_lines
    ~because:
      "a scheduled job's crontab line runs 'bondi-server run' inside the \
       orchestrator"
    ~unreadable_note:None
    ~consequence:
      "An older image ignores the arguments and serves instead, so the job \
       would fail at its next fire rather than now."
    ~retry:"deploy again" version

(* The second floor, and the earlier of the two: the first release whose server
   binary is a group of subcommands at all rather than a single program that
   serves. 0.15.0 -- tag v0.15.0, commit b2fee6c -- is where deploy, run, status
   and check arrived together, which is why one number covers every caller that
   runs one of them.

   It is deliberately a release below minimum_for_exec_lines and not the same
   number. A 0.15.x box answers a deploy and a status correctly; the only thing
   it cannot do is write an exec line into its own crontab, and refusing it here
   would refuse a box that works for the capability actually being used.

   Not read by the release recipe: the recipe refuses a tag below the highest
   floor, and a tag that clears that one clears this one by construction. The
   pair is held separately from the string for the same reason the pair above
   is. *)
let command_surface_major = 0
let command_surface_minor = 15
let minimum_for_command_surface = "0.15.0"

let answers_command_surface version =
  gate ~floor_major:command_surface_major ~floor_minor:command_surface_minor
    ~minimum:minimum_for_command_surface
    ~because:
      "this command runs a 'bondi-server' subcommand inside the orchestrator \
       container"
    ~unreadable_note:None
    ~consequence:
      "An older image has no subcommands: it ignores the arguments and starts \
       a second server against a port already bound, so the command would fail \
       without ever running."
    ~retry:"try again" version

(* The third floor: the first release whose server reads a
   service's volumes from the deploy payload and mounts them. A server before it
   reads the payload strictly and refuses the whole deploy over a field it does
   not know, which is loud but arrives after the payload was sent and names a
   field rather than the release that fixes it.

   The release that carries volumes carries the subcommands and the exec-line
   writer by construction, so a payload that mounts volumes is held to this
   floor alone. The pair is held separately from the
   string for the same reason the pairs above are, and the patch is not read
   because this floor's patch is 0. *)
let volumes_major = 0
let volumes_minor = 23
let minimum_for_volumes = "0.23.0"

let mounts_volumes version =
  gate ~floor_major:volumes_major ~floor_minor:volumes_minor
    ~minimum:minimum_for_volumes ~because:"the service declares volumes"
    ~unreadable_note:(Some ", which only a server from that release mounts")
    ~consequence:
      "An older server does not know the field and refuses the whole deploy."
    ~retry:"deploy again" version

(* The fourth floor: the first release whose server starts a
   cron job's container under the journald logging driver. The Alloy
   configuration this client generates reads cron jobs' lines from the host
   journal and no longer from the Docker path, so against an older server the
   configuration is accepted, Alloy runs, and every cron line is lost without
   anything failing. *)
let journald_major = 0
let journald_minor = 25
let minimum_for_journald_capture = "0.25.0"

let captures_cron_to_journald version =
  gate ~floor_major:journald_major ~floor_minor:journald_minor
    ~minimum:minimum_for_journald_capture
    ~because:
      "alloy is declared, and the configuration setup writes reads cron jobs' \
       lines from the host journal"
    ~unreadable_note:
      (Some ", which only a server from that release writes there")
    ~consequence:
      "An older server logs cron jobs to the Docker path the configuration no \
       longer reads, so every cron line would be lost without an error."
    ~retry:"check it with bondi status" version

(* The fifth floor: the first release whose server deploys a service with no
   traefik: block, under simple, with no Traefik labels. An older server pulls
   the image and then refuses to build a container it cannot label, so the
   deploy fails after the box has done work, naming a field rather than the
   release that fixes it.

   The pair is held separately from the string for the same reason the pairs
   above are, and the patch is not read because this floor's patch is 0. *)
let proxyless_major = 0
let proxyless_minor = 32
let minimum_for_proxyless_service = "0.32.0"

let deploys_proxyless_service version =
  gate ~floor_major:proxyless_major ~floor_minor:proxyless_minor
    ~minimum:minimum_for_proxyless_service
    ~because:"the service declares no traefik: block"
    ~unreadable_note:(Some ", which only a server from that release deploys")
    ~consequence:
      "An older server pulls the image and then fails, because it cannot run a \
       service without Traefik labels."
    ~retry:"deploy again" version

(* The sixth floor, and the highest: the first release whose server carries
   [bondi-server unschedule], which takes a job's crontab line and files off the
   box. An older server has no such subcommand and refuses it as a mistyped
   command, so nothing is removed and the job keeps firing; the refusal names a
   command rather than the release that has it.

   It is setup that asks, after it has converged the orchestrator to
   bondi_server.version, so the version this is decided against is that one.
   The release that carries it clears every lower floor by construction, so
   this is the floor the release recipe reads. The pair is held separately from
   the string for the same reason the pairs above are, and the patch is not read
   because this floor's patch is 0. *)
let unschedule_major = 0
let unschedule_minor = 33
let minimum_for_unschedule = "0.33.0"

let removes_cron_jobs version =
  gate ~reading:Asked_for ~floor_major:unschedule_major
    ~floor_minor:unschedule_minor ~minimum:minimum_for_unschedule
    ~because:
      "setup removes the cron jobs bondi.yaml no longer declares by running \
       'bondi-server unschedule' inside the orchestrator"
    ~unreadable_note:(Some ", which only a server from that release has")
    ~consequence:
      "An older server has no such subcommand and refuses it, so the jobs \
       would stay on the box and keep firing."
    ~retry:"confirm the removal it lists" version
