# Bondi 🏖️

> Bondi blue belongs to the cyan family of blues. It is very similar to the Crayola crayon color "blue-green". [^1]

[^1]: https://en.wikipedia.org/wiki/Blue-green#Bondi_blue

Dead simple deployment tool for Dockerized services.

## What does it do?

Bondi is both a server and a CLI.

The server:
- runs the deployments the CLI sends it over SSH
- pulls the Docker image and runs it
- manages Traefik for TLS and routing, the host's cron entries, and an optional log-shipping sidecar

The CLI:
- installs Docker on the server if the server reports it is not installed — a
  version probe that cannot be read at all stops the run instead, since
  installing Docker restarts the daemon and every container with it
- pulls and runs the bondi-orchestrator Docker image
- triggers deployments of your service/workload's Docker image to the server

## Prerequisites

- A server with a public IP address
- SSH access to the server and `~/.ssh/known_hosts` file configured
- A Docker image for your service/workload
- DNS `A/AAAA` records pointing your domain to the server IP
- Firewall/security groups allow inbound `80/tcp` and `443/tcp` for Traefik

## Usage (WIP)

For a step-by-step walkthrough covering services, deployment strategies, cron jobs, Alloy, and managed containers, see the **[Usage Guide](USAGE.md)**.

1. Install the CLI (Homebrew)

```bash
brew tap puravida-software/homebrew-bondi
brew install bondi
brew upgrade bondi
```

> **Read [INSTALLATION.md](INSTALLATION.md) before relying on the above.** Homebrew
> is not available everywhere Bondi is used; where it is not, the CLI is a manual
> install and does *not* follow a release. That doc also covers the four separate
> places a Bondi version lives (tap, workstation CLI, orchestrator image, and each
> consuming repo's `bondi_server.version`), how to tell which of them a given fix
> needs, and why `bondi --version` is not sufficient to establish what you are
> running. **The Homebrew formula is Linux x86_64 only**; macOS is not
> built.

2. Initialise the project config file

Make sure you are inside the project directory, then run:

```bondi init```

3. Configure the project config file as needed:

Edit the `bondi.yaml` file to configure the project.

> Make sure the necessary environment variables are exported in your shell.

4. Setup the bondi-orchestrator in your server, this will install and run:
- Docker
- the Bondi orchestrator

```bondi setup```

5. Deploy your workload (this also starts Traefik when the service declares `traefik:`)

Single service:

```bondi deploy my-service:v1.2.3```

Multiple targets (service and cron):

```bondi deploy my-service:v1.2.3 backup:v2 cron-job:v3```

6. Check the status of the deployed workload

```bondi status```

### Managed containers

Beyond your service and its cron jobs, `bondi.yaml` can declare long-running supporting containers — a broker gateway, a queue, a cache — under `managed_containers`. `bondi setup` keeps them converged: started at the tag you pinned, recreated when the declaration changes, and stopped, removed and cleaned up when you delete them from the config. Secrets are passed by file reference rather than on the command line, so they stay out of `docker inspect`. See the [Usage Guide](USAGE.md#5-managed-containers).

### Removing a cron job

Delete the job from `cron_jobs` and run `bondi setup` at a terminal. For each server, setup lists the jobs it fires that `bondi.yaml` no longer declares for it and asks `remove them? [y/N]`. Only `y` or `yes` removes them: each job's crontab line comes off the box first, then its run and secrets files, and a run already under way finishes. With no terminal, as in CI, setup removes nothing and names each job, and no flag overrides that. Lines outside Bondi's crontab section are never touched. A box holds one manifest's cron jobs: running `bondi setup` from a different `bondi.yaml` against a shared box offers to remove the first manifest's jobs, and the confirmation is the guard. This needs an orchestrator at 0.33.0 or later. See the [Usage Guide](USAGE.md#cron-jobs-bondiyaml-no-longer-declares).

### Alerting on cron job outcomes

A cron job can classify each run's exit code into a `success`, `failure`, or `critical` severity and POST a generic alert to per-severity `https` sink URLs — a paging endpoint for `critical`, a dashboard for `failure`. Defaults are `0` → success and non-zero → failure; specific codes can be raised to `critical`. Delivery is best-effort and never changes the job's outcome. A run that never started counts as a failure, so a job is never silently skipped. See the [Usage Guide](USAGE.md#alerting-on-job-outcomes).

### Persistent data (volumes)

A service can mount host directories under `service.volumes`, so what it writes survives a deploy. Both strategies mount the same directories, and during a blue-green switch both containers mount them at once. Bondi never creates, chowns or deletes a host path: you create each directory, and a deploy is refused before anything changes if one is missing on a server. Volumes need orchestrator `0.23.0` or later. See the [Usage Guide](USAGE.md#persistent-data-volumes).

### Recovering from a server image that will not start

Server images `0.8.2`, `0.9.0`, `0.10.0` and `0.10.1` cannot start. The binary they package links `libzstd.so.1`, which those images do not ship, so the loader aborts before the server runs and the container exits `127`. `latest` pointed at a broken image until the first release after this fix; if you installed it before then, treat it as broken too.

The symptom is a host with no orchestrator container running: it exits `127` the moment it is started, and a `bondi setup` against such an image fails instead of reporting success. Scheduled jobs are the loudest casualty: every crontab line Bondi writes goes through the orchestrator — the current shape `docker exec`s into it, and the legacy shape still in the estate POSTs to it, which on a box running a current orchestrator fails at the connection whatever curl the host has, because a current image serves nothing and no orchestrator `bondi setup` creates publishes a port — so none of them can run.

Check what a server is running:

```bash
ssh YOUR_USER@YOUR_SERVER -- 'docker ps -a --filter name=^/bondi-orchestrator$ --format "{{.State}}\t{{.Image}}\t{{.Status}}"'
```

To recover, pin `bondi_server.version` in `bondi.yaml` to a version that runs — `0.8.1` is the newest known-good release before the fix — and run setup again:

```bash
sed -i 's/^  version: .*/  version: 0.8.1/' bondi.yaml
bondi setup
```

`bondi setup` now verifies that the orchestrator is actually ready before reporting success: it waits for the container to reach a running state, runs `bondi-server check` inside it, and requires the marker that check writes to come back out of the container's log stream. A version that cannot start fails the command with the container's exit code and logs instead of printing success.

## Available Commands

- `bondi init` - Initialize a new Bondi project
- `bondi setup` - Set up the bondi-orchestrator on configured servers
- `bondi deploy NAME:TAG [NAME:TAG ...]` - Deploy services and cron jobs by name and tag
- `bondi status` - Get the status of the deployed workload on all servers

## Server Commands

The orchestrator image's entrypoint is the `bondi-server` binary, and that binary
is a command group. Run with no command — which is how `bondi setup` starts it on
your server — it idles, so the container stays up and there is something for the
subcommands to run inside. Every question Bondi answers about a box it answers
through one of them: `bondi deploy` and `bondi status` run them over SSH, and so
can an operator who is already on it:

```bash
ssh YOUR_USER@YOUR_SERVER -- 'docker exec -i bondi-orchestrator bondi-server status'
```

- `bondi-server deploy` - Deploy the payload read on standard input, and write its cron jobs.
- `bondi-server run` - Run the one cron job described by the payload on standard input.
- `bondi-server status [--service=NAME]` - Report what this box is running, as JSON on standard output.
- `bondi-server check [--cron-configured]` - Report whether this box is ready to do its work.
- `bondi-server unschedule` - Remove the cron jobs named on standard input: their crontab lines, then their files.

`deploy`, `run` and `unschedule` read their payload from standard input and
never from the command line. Argv is readable by every process on the box, and
the deploy and run payloads carry registry credentials and the service's
environment variables. `status`
takes a service selector and `check` takes whether the deployment configures
cron; neither is a credential, so both are ordinary flags.

`status` writes the document `bondi status` renders its table from, produced by
the server's own encoder — one implementation of the question and one encoding of
its answer, whether you ask from your laptop or from the box itself.

`check` is how you ask a box whether it is ready. It connects to the Docker
socket, creates and removes a file in the crontab spool when
`--cron-configured` is given, writes a marker line to the diagnostic sink,
and — again only with `--cron-configured` — compares the Bondi section of the
host's crontab against the cron payload directory, reporting a line that fires a
job whose payload files are gone or a job whose files no line fires. It then
reports **every** probe that failed rather than the first — a box with two
faults that reports one costs a second trip to it. The JSON verdict goes to
standard output whether or not the box is ready, since the failing document is
the one that names what is wrong; the reasons go to standard error beside it.

Taking that reading is not free, which matters if you are thinking of wiring it
into a `HEALTHCHECK` or a polling loop: the marker line lands in the container's
log stream on every invocation, and `--cron-configured` bumps the spool
directory's mtime, which is the signal cron watches for a changed database and so
makes the host's cron reload. Those two are the whole cost: the Docker socket and
the crontab-versus-payload comparison write nothing. Both are unremarkable for a
one-shot gate. Ask once, not on a timer.

Every subcommand leaves behind one of these:

| Exit code | Meaning |
|---|---|
| `0` | Success. |
| `1` | A failure to carry out a well-formed request. |
| `2` | A request that was wrong as written — a payload that does not decode or holds a value the server refuses (a malformed image reference, an image with neither tag nor digest, an unroutable or reserved service name, a bad `acme_ca_server`). |
| `3` | The box is not ready; it named what is wrong. |

`123`, `124` and `125` belong to the command-line library itself and mean an
error reported on standard error, a command-line parsing error, and an unexpected
internal error respectively. `bondi-server --help` lists every code, per
subcommand; `bondi-server --version` reports the version the image was built
with, and `unknown` where no release built the binary.

## Deployment Strategies

Bondi will eventually support two deployment strategies:

- **Simple**: Pull the new image, stop the old container, and run the new container.
- **Blue-green**: Start the new container, wait until its health check passes, wait a short settle, then stop the old container while it is still attached to the network. Traefik drops it when it exits.

## Roadmap

Docs:
- [ ] Add docs for the CLI
- [ ] Add docs for the server

Use cases:
- [x] `bondi status` - Show all containers on all servers
- [x] Subcommands for Docker, e.g. `bondi docker logs`, `bondi docker ps`
- [x] Redeploy Traefik
    - e.g. config changed, but same Traefik version
- [x] Allow for cron workflows to be used
    - configure the underlying cron utility
    - Bondi runs the cron job itself
- [x] `status` should show the status of all Bondi
    - service(s)
    - cron jobs
    - bondi-orchestrator
    - Traefik
- [x] Add blue-green deployments for services
- [ ] Add Alloy support for Grafana Cloud
- [ ] Allow custom healthchecks in bondi.yaml for images without a built-in HEALTHCHECK
- [ ] When the cron job finishes, call a service like healthchecks.io
- [x] Allow removing a cron job
- [ ] Allow removing a service
- [ ] Define (and update) consistent naming for the different concepts and moving parts in Bondi
- [ ] Allow multiple server workflows to be used
- [ ] Keep X amount of previous Docker images
- [ ] Remove old bondi-orchestrator containers on the server
- [ ] Automated cleanup of orphaned cron temp containers

Solve:
- [ ] What to do if deploying the same version again?
- [ ] Should we hardcode the `www` in the domain name?

Misc:
- [x] Add Traefik for TLS
- [x] Increase coverage to a decent level
- [x] Add CD pipeline that creates a new release with executables (multiple OSes)
- [x] Create a `common` library for shared code between the client and server, there's quite a bit of duplication between the two.
- [ ] Proper timezone handling for cron jobs
- [ ] Add CD pipeline that pushes the Docker image to Github
- [ ] Improve error messages
    - e.g. bondi: internal error, uncaught exception:
       Mustache.Render_error:
       Line 4, characters 18-35: the variable 'REGISTRY_USER' is missing.
       Raised at Mustache.raise_err in file "mustache/lib/mustache.ml", line 349, characters 25-59
- [ ] Optimise SSH remote execution
    - e.g. create a single SSH connection and re-use it for multiple commands
- [ ] Add a UI/TUI for the server
