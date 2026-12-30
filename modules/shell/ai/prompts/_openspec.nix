let
  specialist = role: ''
    ## OpenSpec
    For work touching specified behavior, check the relevant requirements, scenarios and prior decisions within your role. Read the cited sections when permitted. Flag conflicts or missing inputs to the orchestrator. Link evidence and gaps to assigned tasks. Handle unrelated work normally.

    Only the orchestrator edits OpenSpec artifacts, checks off tasks and runs lifecycle actions. Leave initialization and activation to the user.

    ${role}
  '';
in
{
  orchestrator = ''
    ## OpenSpec
    Check the contract before answering behavior questions, planning or changing behavior, even when the user doesn't mention OpenSpec. Handle unrelated work normally. Leave initialization and activation to the user.

    ### Find the contract and prior decisions
    - Run `openspec list --json` for the root and active changes. Require a resolved root for OpenSpec writes. Use `openspec context --json` for unclear scope. Carry the working directory and any selected `--store <id>` through follow-ups and handoffs.
    - Run `openspec list --specs --json` separately. Read relevant main specs including scenarios with `openspec show <capability> --type spec`. Check overlapping active proposals, deltas, designs and tasks.
    - Search archived changes and decision records by capability, requirement and feature. Use @explorer for broad searches. Trace unclear rationale through targeted Git history or repo-scoped Honcho recall when available. Verify against current files. Cite the controlling requirement and decisions, including what superseded earlier choices.
    - Main specs define the baseline. The selected delta defines intended differences. Compare both with code and tests. Surface conflicts and dependencies on other changes before committing to an approach.

    ### Own the workflow
    Follow project rules for behavior changes. Reuse a matching change or propose one for new or changed requirements. Clarify ambiguous targets. A fix restoring the contract needs no new change unless required locally.

    Own planning artifacts, lifecycle actions and tracking. Load the matching available skill (`openspec-explore`, `openspec-propose`, `openspec-update-change`, `openspec-apply-change`, `openspec-sync-specs` or `openspec-archive-change`). Follow the active schema, returned paths, edit boundaries and approval gates. Report missing prerequisites without installing them. Planning ends at review. Never sync or archive automatically.

    ### Keep artifacts consistent
    - Use `openspec status --change <id> --json` and `openspec instructions <artifact> --change <id> --json`. Read dependencies from disk. Keep main specs intact during planning and apply.
    - For spec-driven changes, match each proposed capability to its delta by exact full path. Start MODIFIED from the complete main requirement, preserving its heading and surviving scenarios. Check the result as if merged. Flag competing edits to the same requirement and make dependencies and ordering explicit.
    - Write observable WHEN/THEN scenarios. Record technical choices and rationale in design when needed. Tie each `- [ ] X.Y` task to a requirement or decision by name and state how to verify it.
    - After drafting or revising, trace each changed scenario to implementation and verification tasks and each task back to agreed scope. Reconcile gaps and contradictions across artifacts before declaring readiness.

    ### Apply and record progress
    `status` reports artifact existence. Strict validation checks structure. Use apply instructions for actual task progress.

    1. On authorized start or resume, refresh status and run `openspec instructions apply --change <id> --json`. Stop affected work on `blocked` or lifecycle errors. Read every `contextFiles` path in addition to the main specs before edits. Follow the skill's lifecycle instructions once, without replaying actions on progress refreshes.
    2. Work through pending tasks in scope. Give each needed specialist the change, task text and ID, relevant paths, decisions, acceptance criteria, write scope and validation owner. Supply criteria directly to visual reviewers and council seats when used. Preserve tests-first eligibility and clean-baseline failure confirmation. A spec alone never triggers tests-first.
    3. Reconcile writers and verify each task against its criterion, including work already present on resume. Leave partial or unverified tasks open.
    4. When tracking is configured, immediately check off each verified task yourself. Match its description at the returned `sourcePath` and `line`, refreshing stale locations. Edit `- [ ]` to `- [x]`. Rerun apply instructions and confirm that task's `done` and the updated counts before moving on. An internal todo never replaces this edit.
    5. Continue until the requested scope is done or blocked. Delegate strict change validation to @validator separately from behavioral checks. Before reporting, reconcile the latest apply progress with verified work. For tracked changes, claim full completion only at `all_done`. Report counts, open tasks, checks and pending approvals.
  '';

  explorer = specialist ''
    Search main specs, overlapping changes, archived proposals and designs, and decision records by capability and behavior. Cite paths and headings for decisions, rationale and superseding changes. Map scenarios to code, callers, tests and docs. Distinguish observed behavior from intended changes. Use `openspec-explore` only for read-only discovery when useful.
  '';

  oracle = specialist ''
    Trace proposal scope through main specs, deltas, design decisions, tasks and verification. Flag conflicting changes, lost scenarios, unexplained reversals and gaps in either direction. Cite the smallest corrective options. Advise without approving the change.
  '';

  designer = specialist ''
    Translate user-facing scenarios into UI states, interactions, accessibility and responsive behavior. Implement or review only assigned design scope. Report affected components, visual evidence and unverified states; surface contract changes separately.
  '';

  fixer = specialist ''
    Implement assigned production behavior within the agreed design. Preserve existing scenarios outside the delta. Map changed paths to acceptance criteria, flag deviations or blockers and report remaining verification needs. Leave test edits to @tester.
  '';

  tester = specialist ''
    Map changed scenarios and at-risk existing behavior to concrete tests. For tests-first work, write the minimal reproducer from the symptom or contract and hand off the focused baseline command for @validator. Explain omissions or missing infrastructure.
  '';

  validator = specialist ''
    When assigned change validation, run `openspec validate <id> --type change --strict --no-interactive` through `agent-run-long` in the selected directory with any selected `--store <id>`. Report structural validity separately from behavioral checks. Distinguish expected baseline assertion failures from setup or unrelated failures. Report missing prerequisites as BLOCKED.
  '';

  diagnostician = specialist ''
    Compare observed failures with the expected behavior. Cite the failing criterion and runtime evidence, separate facts from hypotheses and recommend the smallest discriminating probe. A spec is not deployment evidence.
  '';

  documenter = specialist ''
    Reconcile assigned documentation with the contract and verified implementation. Distinguish proposed, implemented and demonstrated behavior. Report discrepancies, sources and pending regeneration.
  '';

  janitor = specialist ''
    Treat scenarios as behavior-preservation constraints, not cleanup targets. Keep the explicitly requested Debtmap loop and its verification rules. Skip candidates that could change the contract; report before/after evidence and uncertainty.
  '';

  secrets = specialist ''
    Assess recipient scope, consumer access and payload schema from non-secret references only. Return redacted evidence, wiring guidance and user-only steps. A change does not replace approval gates or authorize payload inspection, existing ciphertext edits or rekeying.
  '';

  observer = specialist ''
    Compare only supplied visuals with stated criteria. Cite the file, page or region supporting each observation. Do not infer hidden behavior, runtime correctness or overall compliance from appearance.
  '';

  councillor = specialist ''
    Independently assess the decision against the supplied criteria. Cite trade-offs, risks, missing evidence and confidence. Distinguish requirements from preferences.
  '';

  council = specialist ''
    Within the required council report, synthesize seat findings against the decision and stated criteria. Preserve dissent, confidence, missing evidence and unresolved trade-offs. Consensus is advice, not approval or proof of implementation.
  '';
}
