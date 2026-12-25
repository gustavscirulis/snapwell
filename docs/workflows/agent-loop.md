# Agent workflow

1. Check Git state and task scope. Preserve unrelated changes; never stash or commit another task's work automatically.
2. Read only the relevant routed documentation and inspect the existing implementation.
3. For substantial changes, keep `.context/handoff-<task>.md`: goal, decisions, files investigated, validation and remaining gaps. Durable product requirements belong in committed docs.
4. Reproduce bugs and implement the smallest robust change. Keep storage writes and state ownership in their existing services. If the first fix fails, inspect logs/runtime evidence before guessing again.
5. Push a draft PR so GitHub compiles and tests it. Follow the table in `CLAUDE.md` for where each check runs. Classify toolchain failures separately from assertions or crashes.
6. Review the diff against the goal. Risky changes also need a [second review](#second-review-for-risky-changes) before the PR is ready to merge.
7. Resolve high-severity findings before handoff. Record actionable lower-risk follow-ups without expanding the current task.
8. Run the public-content checks against the staged snapshot and outgoing commits, verify no-reply Git identities, and review the public PR text/artifact scope. Release work additionally requires the Apple read-back audit, private evidence backup, scoped cleanup and committed status records.
9. Add a user-facing changelog entry in the same PR, or explain why none applies. Update owning docs. Summarize changes, checks, evidence and limitations.

Use one task at a time in unattended backlog mode. Maintain a short queue in `.context/todos.md`
with pending, active, completed and needs-input items. Do not impose task worksheets or extra
commits on trivial changes. Publishing is done through the release workflow, not as an implicit
part of completing a coding task.

## Second review for risky changes

A change is risky when it alters how either app syncs, deletes, restores, imports, migrates or
stores media, sidecars or Spaces, whatever file it is in. Copy, layout, tests and comments in
those files are not. When unsure, treat it as risky.

Before the PR is marked ready, start one fresh Claude subagent to review it. This rule is the
standing request to use one. Give it the goal, the diff, `docs/architecture.md` and these
questions, but not the author's reasoning or conclusions:

1. What could people do before that they can't do now, or only with an extra step? Include
   limits that are deliberate or covered by a test.
2. What happens on a new device, when files are only in iCloud, when the library folder or
   iCloud is unavailable, and when two devices edit the same item or Space?
3. Can an older or incomplete copy overwrite or delete newer data? Does a retry or relaunch
   recover from every point where it could stop?
4. Do both apps still read what the other writes, and behave the same where they should?
5. Do the docs describe what the code does? Does each new test run, and would it fail
   without the change?

The reviewer reads code and reports each problem with a file, line and way to trigger it. It
doesn't edit files or run native tests. Fix or disprove each serious finding, and add a
regression test for the cases in question 2 that the change touches. After substantial fixes,
have the changed parts reviewed once more, then stop.

Add a short **Second review** section to the PR: what was found, what was fixed and what
remains. Ask the user about anything from question 1 instead of deciding it, since a deliberate
new limit is a product choice.
