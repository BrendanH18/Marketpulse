# Roadmap

[Back to the README](../README.md) · [User guide](usage.md) · [App 1.0 plan](app-plan.md) · [Contributing](../CONTRIBUTING.md)

MarketPulse is a free app that Canadian investors can download and use without a
terminal on macOS, with the CLI and TUI staying first-class on macOS and Linux.
There is no Windows build. Feature direction is **local-first Canadian ledger
correctness**; the decisions behind the app are in the [App 1.0 plan](app-plan.md).

**GitHub issues are the source of truth** for agents and humans. This page is a
pointer: claim and track work on the issues themselves.

## Status (2026-12-11)

- **3.2.0** is the release in [#278](https://github.com/BrendanH18/Marketpulse/issues/278),
  after [v3.1.0](https://github.com/BrendanH18/Marketpulse/releases/tag/v3.1.0)
  (2026-11-19) and [v3.0.0](https://github.com/BrendanH18/Marketpulse/releases/tag/v3.0.0)
  (2026-11-14), the first with the Mac app. It ships much of the tax and contribution-room
  work planned for 3.3.0 together with the 3.2.0 items: broker FX rates, cost-base
  increases, identical-property pools, the year-end tax-loss plan, superficial-loss
  and contribution-room fixes, the 2027 TFSA limit, backup restore preview (#171,
  #173), `backup verify --all` (#176), automation history (#180), the T1135
  estimate (#179), and privacy and export fixes. A 3.1.0 ledger migrates from
  schema 1 to schema 6, and 3.1.0 refuses the migrated ledger; the upgrade and
  rollback rehearsal passed on #278. [Changelog](../CHANGELOG.md#320---2026-12-11)
- **QA:** no release has completed the [QA checklist](qa.md): the
  [2026-11-20 UI audit](ui-audit-2026-11-20.md) left 17 of 28 items unverified,
  including the clean install.
- **Dropped:** Windows. The maintainer decided on 2026-11-14 to support macOS and
  Linux only ([#150](https://github.com/BrendanH18/Marketpulse/issues/150)).

## Next

The proposed plan for December 2026 to May 2027 is in
[plan-2026-12-to-2027-05.md](plan-2026-12-to-2027-05.md). It covers five themes:

1. Release 3.2.0 and close safety gaps: restore confirmation that checks the live
   ledger, private file permissions, and the 2027 TFSA limit (December). Shipped in 3.2.0.
2. Tax and contribution-room correctness, released before tax slips arrive
   (January to mid February). Much of this shipped early, in 3.2.0.
3. Mac app parity and resilience (February to March).
4. Trust in the release: a decision on signing, attested artifacts, a complete QA
   pass, and the #25 threat model (March to April).
5. Broker imports and walkthroughs with real users (April to May).

The [3.2.0 release issue](https://github.com/BrendanH18/Marketpulse/issues/278)
tracks publication; the full Mac QA checklist on the release build is separate.
File the remaining work as scoped issues before starting it. Bulk "N improvements" batches and new `report`/`summarize` datasets are paused
for this milestone.

## Later

| Issue | Summary |
| --- | --- |
| [#25](https://github.com/BrendanH18/Marketpulse/issues/25) | Optional at-rest encryption |

## Done

| Area | Issues |
| --- | --- |
| Release trust and install path | #18, #19 |
| Financial-core coverage gates | #20 |
| Broker CSV profiles and importer ergonomics | #21, #22 |
| Quote resilience and a second provider | #23, #49 |
| CLI and TUI module splits | #24 |
| Mac app: Phases 1 and 2 of the plan, and French (Canada) | #31, #33–#46, #55 |
| App 1.0 for macOS, released as v3.0.0 | #32, #152 |
| Offline CLI inspection, `report` and `summarize` (89 datasets, 197 shared operations) | 20 issues from #104 to #143, #145, #153, #162, PR #191, [#212](https://github.com/BrendanH18/Marketpulse/issues/212), [#235](https://github.com/BrendanH18/Marketpulse/issues/235), [#251](https://github.com/BrendanH18/Marketpulse/issues/251), [#252](https://github.com/BrendanH18/Marketpulse/issues/252) and [#259](https://github.com/BrendanH18/Marketpulse/issues/259) |
| New and imported sales checked at their date | #149 |
| MarketPulse 3.1.0 | #169 |
| Backup restore preview and verification (3.2.0) | #171, #173, #176 |
| Automation history and T1135 estimate (3.2.0) | #179, #180 |

## Closed as not planned

| Issue | Why |
| --- | --- |
| [#27](https://github.com/BrendanH18/Marketpulse/issues/27) | The old roadmap issue, superseded by this page. |
| [#47](https://github.com/BrendanH18/Marketpulse/issues/47) | Accessibility: the code shipped in 3.0.0 (#83), but the Accessibility Inspector audit and the VoiceOver walkthrough are not planned. Unverified as a result: how VoiceOver reads the rebuilt window, such as the value line as a slider and each table row as one line ([QA](qa.md) item 26). |
| [#48](https://github.com/BrendanH18/Marketpulse/issues/48) | Persistent backend process: the [measurements](performance.md) supported deferring it (a zero-delay offline engine refresh takes about 0.2 s on hosted macOS), and the Windows app it would also have served was dropped. Open a new issue with native app timings if refreshes feel slow. |

## Dropped

Windows (#26, #50–#53, #97, #99, #100, #114): built, then removed before any
release. See [#150](https://github.com/BrendanH18/Marketpulse/issues/150) and
[ADR 0002](adr/0002-no-windows-build.md).

## For agents

Read [AGENTS.md](../AGENTS.md) first: it covers claiming issues, checks, and the
handoff protocol for switching between agents mid-task.

1. Pick **one** open issue outside Later (prefer `agent-ready`; skip
   `needs-decision`). If there is none, ask the maintainer instead of starting
   unlisted work.
2. Treat that issue's scope and acceptance checkboxes as the contract.
3. Keep the work to that issue; do not bundle unrelated roadmap items.
4. Use fictional portfolio data in tests, docs, and screenshots.
5. Never report an app QA item as passing that you did not see.
