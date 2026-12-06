# Agent guide

These rules are for coding agents that work on this repository. They apply to human contributors as well.

The repository is the complete configuration of Apollo, a single NixOS server, and a public showcase. The [README](README.md) explains the layout. [Design](docs/design.md) records goals, decisions, and rejected alternatives. [Security](docs/security.md) records the security measures and their reasons. [Development](docs/development.md) describes validation and testing. [GitHub issues](https://github.com/mkoppmann/nixos-configuration/issues) track open work. The repository holds everything needed to continue the work. Don’t rely on earlier chat sessions.

## Hard rules

- Never access Apollo. Agents edit the repository. The operator reviews, pushes, deploys, and runs commands on the server. Hand over commands instead.
- Never read, print, or edit secret values, in `secrets/`, on the server, or in command output. Declare secrets in Nix. The operator sets the values ([secrets](docs/secrets.md#editing-secrets)). Commands for the operator must not print unfiltered output that can contain secrets or tokens. Extract the needed fields with `grep -o` or `jq`.
- The repository and its issues are public. Don’t include secret values, references to agent tooling, or details of the operator’s other machines or network. Name them by their role, such as “the photo server”. Fix a weakness before you describe it. Until then, phrase issues and commits as improvements.
- Never build `path:.#apollo`: it copies untracked files into the world-readable Nix store.
- Never change `system.stateVersion`.
- Change application data only through the applications’ official tools, such as `nextcloud-occ`, `ak`, or `pleroma_ctl`. Never edit database entries directly. Read-only queries for diagnosis are fine.

## Working together

- Challenge assumptions, including the operator’s. Explain the problem before you propose a solution. Recommend one option instead of a list of all options.
- Prefer the simplest design that works. Tools and abstractions need a concrete payoff on a single host.
- Read the issue before you start. Record new decisions in [design](docs/design.md) or [security](docs/security.md) in the same branch as the change. Keep issues current, or tell the operator which issues need an update.

## Changes

- Work on a branch with a short, natural kebab-case name. The operator may have `main` checked out.
- Each service module owns everything of its service. Host concerns go in `modules/system/`, and services go in `modules/services/`. `configuration.nix` holds the single, explicit import list.
- Validate with `nix fmt` and `nix flake check --no-build --all-systems`. Nix ignores files that Git doesn’t track: `git add` new files first.
- Prove that a refactor leaves the system unchanged: [compare derivations](docs/development.md#comparing-system-builds).
- A macOS machine can’t run the VM tests without an `aarch64-linux` builder. With such a builder, build `.#checks.aarch64-darwin.NAME`. `disk-layout` and `gatus-config` exist only as `.#checks.aarch64-linux.NAME`. Only CI builds the `x86_64-linux` checks. A check that passes locally can still fail there.
- Update the docs in the same branch. Keep lists that go stale out of the README.

## Commits

- The message gives the reason for the change: the problem, the decision, and the rejected alternatives. The code and the docs show the change itself.
- Keep the subject under 52 characters and wrap the body at 80. Keep messages lean and qualitative: no measured figures, no AI attribution trailers.
- Until the operator merges a branch, fold each fix into the commit it belongs to: `git commit --fixup COMMIT`, then `GIT_SEQUENCE_EDITOR=: git rebase -i --autosquash origin/main`.
- The operator merges with GitHub’s rebase and merge. Afterward, check that `main`’s tree equals the branch and delete the local branch.

## Pull requests

- Assign every pull request to the operator.
- The description gives an overview of the change for a reader who has not read the commits. Don’t repeat the commit messages.
- Add tips for the review: the starting point, the parts that CI doesn’t cover, and the steps for the deploy.

## Docs and comments

- Docs and comments describe the current state. The commit message describes the change and the previous state.
- Don’t repeat the code or the neighboring text.
- A comment states a fact that the code can’t show, such as the reason for a setting.

## Writing

These rules cover the docs, comments, issues, pull requests, and commit messages. They follow the sentence rules of Simplified Technical English and leave its word list out.

- Start with the fact. Leave out sentences that announce, repeat, or praise, such as “this change aims to” or a closing summary.
- Write one idea per sentence. Use at most 25 words, or 20 in an instruction. Split a longer sentence instead of joining its parts with a semicolon or a dash.
- Use the active voice and name the actor: “Nginx serves the files”, not “the files are served”.
- Put a condition before its command: “If the check fails, read the log.”
- Use the verb instead of its noun: “check the log”, not “perform a check of the log”.
- Use one plain verb instead of a phrasal verb: “start”, not “spin up”.
- Give a verb its actor and its object: “a check sends a mail”, not “a check mails”.
- Name a thing directly, not with a clause that ends on a verb: “the firewall rules”, not “the rules it applies”.
- Write the concrete thing or action: “update the Network section”, not “keep the document current”.
- Give each thing one name and keep that name. A second name reads as a second thing.
- Delete words that claim quality or importance, such as “robust”, “seamless”, “simply”, or “crucial”. Give the reason instead.
- Keep a hedge that states real doubt, such as “may” in a diagnosis, and use it once. Never turn doubt into a fact, and never add a fact that the source doesn’t state.
- Use a list for three or more parallel items or steps, and prose for everything else. Don’t use bold for emphasis, and don’t use emoji.
- Write like a person who knows the system and explains it to a colleague. Leave out the habits of generated text: groups of three for rhythm, “not only X, but Y”, and a motto at the end of a paragraph. Also leave out a heading on a short text and filler such as “note that”.
- Put a reference to another section in its own sentence: “Every login sends a mail. Detection explains the reason for this.”
- Use American English: “organization”, not “organisation”.
- Put a comma before the last item of a list: “dumps, snapshots, and logs”.
- Leave code, commands, paths, identifiers, and quoted output unchanged.
- Use the typographic apostrophe ’ in prose, comments, and commit messages. Code and commands stay ASCII.

## Commands for the operator

- Apollo’s shell is Fish, so wrap multi-line scripts in `sudo bash`. In `/etc/nixos`, run Git only as `sudo -u deploy git …`.
- Deploy only after CI passed. [Operations](docs/operations.md#deployment) describes the steps. Apply network and SSH changes with `nixos-rebuild test` first, and keep a second session open.
