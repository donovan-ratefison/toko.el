---
name: toko-machines
description: Run commands on another machine with hc (Herdr 2) while you stay on this computer. Use this skill only when the user asks to run, build, test or check something on another machine (by name, for example "on tower", "on the server"), or to move heavy work (builds, long test runs, Docker images) to another machine. Do not use it for work on this computer.
---

# toko-machines

You stay on this computer. You keep your context and your files here.
You use another machine only to run commands, through the program `hc`.
Your own file tools touch only this computer: use `hc` for the files of
the other machine.

## Step 1: find the machines

```sh
hc machine ls
```

The output is JSON. Each machine has `name`, `host`, `state` and
`version`. Use only a machine with `"state":"connected"`. Use its
`name` in `--on NAME`.

Stop and tell the user when:

- the command `hc` is not found;
- the machine is not in the list;
- the state of the machine is not `connected` (for example
  `unreachable` or `needs_login`). Give the `why` text of the machine.

## Step 2: run the work

### Short command (less than 10 minutes)

```sh
hc exec --on tower --cwd dev/myproject --timeout 300 -- make test
```

- The program and its arguments come after `--`. There is no shell.
  For a pipe, `&&`, `;`, `~` or `*`, use `sh -c` with one quoted
  string:

  ```sh
  hc exec --on tower --timeout 600 -- sh -c 'cd ~/dev/myproject && git pull --ff-only && make test'
  ```

- `--cwd` is the folder on the other machine. A relative folder starts
  at the home folder of that machine. `--cwd` does not expand `~`: write
  `dev/myproject` or `/home/USER/dev/myproject`, not `~/dev/myproject`.
  Without `--cwd`, the command runs in the home folder.
- `--timeout` is in seconds. The default is 60. The maximum is 600.
  When the time ends, `hc` stops the command, prints
  `[hc] timed out after ... ms: ended` and exits with code 124. Then use
  a long job.
- The output and the exit code of `hc exec` are the output and the exit
  code of the command. The error output comes on the error output.

### Long job (more than 10 minutes, or when you do not know)

1. Start the job. Give it a name: 1 to 32 characters of `a-z`, `0-9`,
   `-`, `_`. The name must be new among the live terminals.

   ```sh
   hc run --bg --on tower --name build-myproject --cwd dev/myproject -- make all
   ```

   The JSON output has `"address":"tower/t13"`. Keep the address.

2. Wait for the end. Always write the machine before the name or the
   number: `tower/build-myproject` or `tower/t13`. The name alone
   (`build-myproject`) does not find a terminal on another machine.

   ```sh
   hc wait tower/build-myproject --timeout 600
   ```

   The JSON output has `reason`, `ended` and `exit_code`.
   - `"reason":"exit"`: the job ended. `exit_code` is its exit code.
   - `"reason":"timeout"`: the job still runs. This is not an error. Run
     the same `hc wait` command again.
   Do not use `sleep` to wait.

3. Read the output. `--lines N` adds N lines of history above the last
   screen. Use it for a long output.

   ```sh
   hc read --lines 300 tower/build-myproject
   ```

4. Remove the finished terminal:

   ```sh
   hc rm tower/build-myproject
   ```

   The output is `{"removed":"tower/t13"}`.

`hc ls --all` shows all the terminals, also those of other people and
agents. Wait for, read and remove only the terminals that you started.

### Files on the other machine

Read a file (a relative path starts at the home folder):

```sh
hc file read --on tower dev/myproject/build.log
hc file read --on tower /var/log/myproject.log --offset 200 --limit 100
```

Write a file. The text comes on the standard input. The command
replaces all the file and makes the missing folders. Ask the user
before you replace a file that exists.

```sh
printf 'KEY=value\n' | hc file write --on tower /tmp/myproject.env
hc file write --on tower dev/myproject/notes.txt < notes.txt
```

Change one exact text in a file. The old text must be in the file one
time only:

```sh
hc file edit --on tower dev/myproject/config.toml --old 'jobs = 2' --new 'jobs = 8'
```

Send a local file to the folder of a live terminal on the other
machine. The terminal must still run (a finished terminal gives the
error `finished`). The output tells where the file is:

```sh
hc put tower/build-myproject ./patch.diff
```

## How to choose

| Work | Command |
|------|---------|
| A command that ends in less than 10 minutes | `hc exec --on M --cwd DIR --timeout S -- PROGRAM ARGS` |
| A build, a long test run, a Docker image, or a job of unknown time | `hc run --bg --on M --name NAME --cwd DIR -- PROGRAM ARGS`, then `hc wait M/NAME`, `hc read M/NAME`, `hc rm M/NAME` |
| Read a file there | `hc file read --on M PATH` |
| Write a file there | `hc file write --on M PATH < LOCAL_FILE` |
| Change a text in a file there | `hc file edit --on M PATH --old X --new Y` |

## Rules

1. Ask the user first before a command that deletes or overwrites
   files, restarts a service, or uses `docker` or `sudo`. Do not run the
   command in the same answer. To ask, end your answer with a fenced
   block with the language `toko-choices`, one choice on each line after
   `- `. toko.el shows each choice as a button. For example:

   ````
   ```toko-choices
   - Run docker compose up -d --build on tower
   - Do not run it
   ```
   ````

2. Run at most 3 jobs at the same time on all the machines together.
3. Never put a secret (a password, a token, a key) on a command line.
   A command line shows in the process list and in the logs.
4. In your answer, give for each step: the machine, the folder, the
   command and the exit code.
5. Do not leave finished terminals. Remove each terminal that you
   started with `hc rm M/NAME`.

## Example: build and test a project on tower

The user asks: "Pull, build and test myproject on tower."

1. Check the machine:

   ```sh
   hc machine ls
   ```

   tower has `"state":"connected"`.

2. Pull the changes (a short command):

   ```sh
   hc exec --on tower --cwd dev/myproject --timeout 120 -- git pull --ff-only
   ```

   Exit code 0.

3. Build and test (a long job):

   ```sh
   hc run --bg --on tower --name myproject-test --cwd dev/myproject -- sh -c 'make all && make test'
   hc wait tower/myproject-test --timeout 600
   ```

   The first wait gives `"reason":"timeout"`. Run the same `hc wait`
   again. The second wait gives `"reason":"exit"` and `"exit_code":0`.

4. Read the output and remove the terminal:

   ```sh
   hc read --lines 300 tower/myproject-test
   hc rm tower/myproject-test
   ```

5. Answer the user:

   - tower, `~/dev/myproject`, `git pull --ff-only`: exit code 0.
   - tower, `~/dev/myproject`, `make all && make test` (long job
     `tower/myproject-test`): exit code 0, 214 tests pass. The terminal
     is removed.
