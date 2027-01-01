# Windows configuration reviews

**Check Git history first, before every change.** Read the relevant commit messages and diffs for the affected files or behavior. Check the tests and standing preferences to understand what earlier fixes protected and why approaches were removed. Only reverse a decision or retry a discarded approach if the owner asks or new evidence warrants it. Explain what changed and verify that earlier failures stay fixed.

This is a personal Windows configuration. Judge changes by their practical benefit on the owner's machine and respect deliberate preferences. Setup intentionally sets UAC to Never Notify. Preserve that choice and omit recommendations to change it unless the owner asks to revisit it.

Prefer small fixes that help in everyday use, especially during installs and updates. The owner rarely runs reset. Flag concrete data-loss risks, but give reset-only edge cases lower priority and avoid broad backup or rollback changes unless requested.

## Standing preferences

When the owner asks to leave something alone, record the decision here so it carries over to future reviews. Include the reason when given. Update the entry if the owner changes their mind. Keep one-time deferrals scoped to the task.

In reviews using this file, briefly mention relevant standing preferences as intentional choices. Leave them out of the proposed fixes and preserve them unless the owner asks to revisit them. Report any separate, concrete failure you find.

- Keep changes proportional to the task. Use existing configuration and shared helpers first. Never duplicate a workflow or add speculative fallbacks, abstractions, or recovery paths. Preserve safeguards for user data, later edits and failed installs. Review the diff and remove unnecessary code. Leave working code alone when the only benefit is fewer lines.
- WinGet and GitGet may both track the same app. Either can update it first. Avoid ownership filters, exclusions or pins solely to prevent this overlap.
- Check for NVIDIA driver updates only. Leave the NVCleanstall app itself alone and install drivers through NVCleanstall. A check in `cup` is sufficient if `upall` cannot use that workflow cleanly.
- Keep Microsoft Store automatic updates and Delivery Optimization peer sharing editable. Preserve the existing setup preferences and avoid policies that lock the controls.
- Keep Codex setup scoped to the standalone profile. The extra T3-managed profiles are temporary.
- Restore saved Windows Terminal settings, managed registry values and service startup preferences on reset. Preserve later edits and leave untracked settings alone.
- Keep the UTC hardware clock tweak in the normal `twk` confirmation. Do not add a separate prompt for it.
- Never add or retain backward compatibility code for retired project implementations, commands, or data formats. Remove obsolete paths when replacing them. If existing local data needs conversion, back it up and migrate it once outside the project. Verify the current implementation can use the converted data.

## Twin projects

- [jehan593/termux-config](https://github.com/jehan593/termux-config) — the owner's Termux setup on Android
- [jehan593/arch-config](https://github.com/jehan593/arch-config) — the owner's Arch Linux setup with Cinnamon

When reviewing or changing shared workflows such as setup, reset, dotfiles, or CLI tools, consult the relevant twin projects. Keep familiar commands and behavior consistent where practical, and account for Windows-specific needs.

## Review priorities

1. **Do the existing tweaks still work?** Start with the local tweaks and their intended effects. Check whether each method still works on the installed Windows edition, build, and app versions. Flag obsolete, ignored, redundant, or conflicting settings. Explain which approaches to keep or replace and why. Distinguish a saved setting from a verified effect.
2. **What useful features are missing?** Compare upstream implementations with what the project already covers. Recommend specific additions that fit the owner's workflow. Explain the benefit, trade-offs, and how to undo each change. Avoid adding complexity solely for feature parity.
3. **What could go wrong?** Report concrete reliability and security issues separately. In full reviews, check WGM and WPM backup and cleanup failures, symlink ownership and backup preservation, GitGet download integrity, and GitGet recovery after failed backup or removal.

Lead the report with tweak validity and useful omissions. State which tweaks were checked and which remain unverified.

## Reference projects

When asked whether this project is up to date, meets modern standards, or uses the best approach, compare the local implementation with current upstream code. For a project-wide review, check all seven references. For a focused question, inspect the relevant ones.

- [ChrisTitusTech/winutil](https://github.com/ChrisTitusTech/winutil) — Windows tweaks and package management
- [Raphire/Win11Debloat](https://github.com/Raphire/Win11Debloat) — app removal and Windows defaults
- [ntdevlabs/tiny11builder](https://github.com/ntdevlabs/tiny11builder) — offline image servicing and component removal
- [undergroundwires/privacy.sexy](https://github.com/undergroundwires/privacy.sexy) — privacy scripts and undo operations
- [StellarSand/privacy-settings](https://github.com/StellarSand/privacy-settings) — privacy recommendations and settings
- [zoicware/RemoveWindowsAI](https://github.com/zoicware/RemoveWindowsAI) — Windows AI features and removal methods
- [memstechtips/winhance](https://github.com/memstechtips/winhance) — Windows customization and app management

Read the actual scripts, configuration, or settings guidance behind each recommendation. Check current Microsoft or vendor documentation for support, deprecations, and Windows build or edition limits. Distinguish offline image changes from operations suitable for a running system.

Compare effectiveness, side effects, privileges, repeat runs, and whether reset restores the user's prior state. Prefer the simplest supported approach that meets this project's goals. Explain when keeping the existing implementation is preferable.

Link findings to local files and upstream source lines pinned to the reviewed commit where possible. Identify any sources or behavior you could not verify. Treat a review as read-only unless changes are requested. Do not execute upstream scripts as part of a review.
