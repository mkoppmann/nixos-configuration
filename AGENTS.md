# Agent guide

These rules are for coding agents that work on this repository. They apply to human contributors as well.

The repository is the complete configuration of Apollo, a single NixOS server, and a public showcase. It holds everything needed to continue the work:

- [README](README.md): the layout.
- [Design](docs/design.md): goals, decisions, and rejected alternatives.
- [Security](docs/security.md): the security measures and their reasons.
- [Development](docs/development.md): validation and testing.

Open work is tracked in the [GitHub issues](https://github.com/mkoppmann/nixos-configuration/issues). Don’t rely on earlier chat sessions.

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

- Work on a branch with a short, natural kebab-case name. The operator can have `main` checked out.
- Each service module owns everything of its service. Host concerns go in `modules/system/`, and services go in `modules/services/`. `configuration.nix` holds the single, explicit import list.
- Validate with `nix fmt` and `nix flake check --no-build --all-systems`. Nix ignores files that Git doesn’t track: `git add` new files first.
- Prove that a refactor leaves the system unchanged: [compare derivations](docs/development.md#comparing-system-builds).
- A macOS machine can’t run the VM tests without an `aarch64-linux` builder. With such a builder, build `.#checks.aarch64-darwin.NAME`. `disk-layout` and `gatus-config` have no `aarch64-darwin` variant: build them as `.#checks.aarch64-linux.NAME`. Only CI builds the `x86_64-linux` checks. A check that passes locally can still fail there.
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

These rules cover the docs, comments, issues, pull requests, and commit messages.

- Write for a reader who knows Linux, networking, and server hosting. Don’t explain terms such as reverse proxy, initrd, VPN, or OIDC.
- Leave out what this reader expects anyway. A few points that matter are better than a complete list. Details belong in the code or in the linked document.
- Start with the purpose or the reason, then give the specifics. Name ports, paths, and settings instead of counting them: “80 and 443 for Nginx”, not “two ports”.
- Join related facts into one sentence. Refer back with “this” or “it” instead of repeating the name. Avoid a row of short sentences that all start with the same subject.
- Use the passive voice where the actor doesn’t matter: “These layers are tested in tests/hardening.nix.”
- Give the reason for a decision in one clause. Describe the mechanism step by step only where the mechanism is the topic.
- Don’t announce a fact before you state it, and don’t repeat or summarize it afterward.
- Delete words that claim quality or importance, such as “robust”, “seamless”, “simply”, or “crucial”. Give the reason instead.
- Shorter, focused texts are in general preferable. Longer texts often just annoy humans and confuse LLMs. Also, that information can get outdated and might get overlooked during updates.
- Keep a hedge that states real doubt, and use it once. Never turn doubt into a fact, and never add a fact that the source doesn’t state.
- Use a list for three or more parallel items or steps, and prose for everything else. Don’t use bold for emphasis, and don’t use emoji.
- Use American English and a comma before the last item of a list.
- Leave code, commands, paths, identifiers, and quoted output unchanged.
- Use the typographic apostrophe ’ in prose, commit messages, and in comments and strings inside code files. Use the ASCII apostrophe ' where the syntax requires it.

## Commands for the operator

- Apollo’s shell is Fish, so wrap multi-line scripts in `sudo bash`. In `/etc/nixos`, run Git only as `sudo -u deploy git …`.
- Deploy only after CI passed. [Operations](docs/operations.md#deployment) describes the steps. Apply network and SSH changes with `nixos-rebuild test` first, and keep a second session open.
