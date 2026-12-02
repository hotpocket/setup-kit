# Temporary measures

Stopgaps with an owner, an end condition and a check (global rule "Temporary
measures"). Remove a row in the commit that ends it.

| measure | owner | end condition | check |
|---|---|---|---|
| Before any install on a box with `component_configs_autopull=yes` whose `$GIT_HOME/.configs` is missing, confirm the hub's `.configs` master equals `refs/released/master` (`git ls-remote git-hub:.configs.git refs/heads/master refs/released/master`: same sha), or pre-place `$GIT_HOME/.configs` at the released commit. Otherwise four clone paths take unreleased commits: the worker preamble, the workstation preamble, phase 06 (which may run their `setup.sh`), and phase 08's clone of a missing repo when a conduct skill is selected (Daybreak Blue DB-02b, Sol C4-S2/F-S4; Fable 2026-12-01). | setup-kit owner (Opus, configs-autopull thread) | all four bootstrap `.configs` from the released ref and verify it before running anything from it (follow-up; needs Brandon's yes) | `grep -ln "refs/released" profiles/worker/preamble-github-auth.sh profiles/workstation/preamble-github-auth.sh profiles/workstation/06-configs.sh profiles/workstation/08-claude-skills.sh` lists all four files |
