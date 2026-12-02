#!/bin/bash
# Claude skills layer: clone the canonical skill repos and symlink each enabled
# skill into ~/.claude/skills/<name>. Edit skills at their source, never the link.
# Specs: components/{gstack,vault,conduct}.md
#   gstack         -> third-party, cloned from its own upstream (~/git/gstack)
#   vault, conduct -> canonical source is the claude-conduct/ subtree inside
#                     ~/git/.configs (github: hotpocket/.configs). The standalone
#                     hotpocket/claude-conduct repo is archived — subtree-merged
#                     2026-07-03 so config (hooks in settings.json) and the
#                     scripts they invoke land in ONE repo, atomically.
SCRIPT_NAME="ws-08-claude-skills"
source "$(dirname "$0")/../../lib.sh"
require_user
init_mode "${1:-}"
CONFIGS_ROLE="$(conf_get configs_role full)"
AGENT_REPO_HOME="${GIT_HOME:-$(dirname "$KIT_DIR")}"  # sibling sources on an agent box

# Claude Code (the `claude` binary) is its own flag, default ON: the conduct
# skills in .configs are useless without it, so skills=yes implies it.
if [[ "$(conf_get component_claude_code yes)" == yes || "$(conf_get component_claude_skills yes)" == yes ]]; then
  section "claude code ($MODE)"
  # Claude Code itself: the native installer, and ONLY that (no npm global, no
  # deb) — it self-updates in ~/.local/share/claude and links ~/.local/bin/claude.
  # Checked by path too: ~/.local/bin is not on PATH in a fresh box's shell.
  if command -v claude >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/claude" ]]; then
    ok "claude code installed ($("$HOME/.local/bin/claude" --version 2>/dev/null | head -1 || echo present))"
  else
    warn "claude code missing"
    do_or_say bash -c 'curl -fsSL https://claude.ai/install.sh | bash' || miss "claude-code: native installer failed"
  fi
fi

# Brevity hook: a UserPromptSubmit hook that puts components/claude-brevity.md
# in front of every prompt. Opt-in — the owner's .configs settings.json carries
# its own; this is for a box without it (configs=no). The hook cats a link the
# kit keeps pointed at its own file, so a moved kit is re-linked on the next run.
if [[ "$(conf_get component_claude_brevity no)" == yes ]]; then
  section "claude brevity hook ($MODE)"
  BR_SRC="$KIT_DIR/components/claude-brevity.md"
  BR_LINK="$HOME/.local/share/setup-kit/claude-brevity.md"
  BR_SETTINGS="$HOME/.claude/settings.json"
  if [[ -L "$BR_LINK" && "$(readlink -f "$BR_LINK")" == "$(readlink -f "$BR_SRC")" ]]; then
    ok "claude-brevity.md linked"
  else
    warn "claude-brevity.md not linked at ${BR_LINK/#$HOME/\~}"
    do_or_say mkdir -p "$(dirname "$BR_LINK")"
    do_or_say ln -sfnT "$BR_SRC" "$BR_LINK"
  fi
  # Only an actual prompt command counts; permissions, prompt hooks and
  # commands under other events may mention the same file without loading it.
  if python3 -I - "$BR_SETTINGS" "$BR_LINK" <<'PY'
import json, shlex, sys
try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
except (OSError, ValueError):
    sys.exit(1)
hooks = data.get("hooks", {}) if isinstance(data, dict) else {}
groups = hooks.get("UserPromptSubmit", []) if isinstance(hooks, dict) else []
suffix = "/.local/share/setup-kit/claude-brevity.md"
# Preserve quotes while tokenizing: single-quoted $HOME is a literal path,
# and quoted ~ does not expand. Never execute a settings command to check it.
paths = {sys.argv[2], '"' + sys.argv[2] + '"', "'" + sys.argv[2] + "'", "~" + suffix}
for home in ("$HOME", "${HOME}"):
    paths.update((home + suffix, '"' + home + suffix + '"'))
for group in groups if isinstance(groups, list) else []:
    entries = group.get("hooks", []) if isinstance(group, dict) else []
    for hook in entries if isinstance(entries, list) else []:
        if not isinstance(hook, dict) or hook.get("type") != "command":
            continue
        command = hook.get("command")
        if not isinstance(command, str):
            continue
        try:
            argv = shlex.split(command, comments=True, posix=False)
        except ValueError:
            continue
        if argv and argv[0] in ("cat", "/bin/cat", "/usr/bin/cat"):
            args = argv[1:]
            if args[:1] == ["--"]:
                args = args[1:]
            if len(args) == 1 and args[0] in paths:
                sys.exit(0)
sys.exit(1)
PY
  then
    ok "settings.json has the brevity hook"
  elif [[ -L "$BR_SETTINGS" ]]; then
    # someone else's file (the owner's .configs): never write through it
    warn "~/.claude/settings.json is managed elsewhere ($(readlink -f "$BR_SETTINGS")) and has no brevity hook — add it there"
  else
    warn "settings.json has no brevity hook"
    if (( INSTALL )); then
      mkdir -p "$(dirname "$BR_SETTINGS")"
      # merge, keeping every other key and hook; whole file or nothing (temp + rename)
      python3 -I - "$BR_SETTINGS" <<'PY' && log "added the brevity hook to ~/.claude/settings.json" || miss "claude-brevity: settings.json merge failed"
import json, os, sys
path = sys.argv[1]
data = json.load(open(path)) if os.path.exists(path) and os.path.getsize(path) else {}
data.setdefault("hooks", {}).setdefault("UserPromptSubmit", []).append(
    {"hooks": [{"type": "command", "command": 'cat "$HOME/.local/share/setup-kit/claude-brevity.md"'}]})
tmp = path + ".setup-kit.tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2); f.write("\n")
os.replace(tmp, path)
PY
    fi
  fi
fi

# The refusing-WebKit check (.configs bin/iphone) needs .configs' link and
# node, not the skills below, so it runs before their gate; opt-in.
if [[ "$(conf_get component_iphone_webkit no)" == yes ]]; then
  source "$KIT_DIR/components/iphone-webkit.sh"
fi
[[ "$(conf_get component_claude_skills yes)" == yes ]] || exit 0

# Default = gstack + EVERY skill dir in claude-conduct (one with a SKILL.md).
# A conf that names a list is an explicit override. The allow-list default it
# replaced ("gstack vault conduct") meant each skill added to .configs needed
# a conf edit on every host, and none got one: a fresh VM (2026-09-08) came
# up without /filmstrip, /vet, /wargame ... (tests/test-claude-skills-all.sh).
# configs=no: no .configs on the box, so gstack is the whole default and the
# conduct-only links below (agents, vault-digest) are not this box's business.
CONFIGS=1; [[ "$(conf_get configs yes)" == no ]] && CONFIGS=0
CONDUCT_SKILLS_SRC="$HOME/git/.configs/claude-conduct/skills"
[[ "$CONFIGS_ROLE" == agent ]] && CONDUCT_SKILLS_SRC="$AGENT_REPO_HOME/.configs/claude-conduct/skills"
SKILLS="$(conf_get claude_skills '')"
if [[ -z "$SKILLS" ]]; then
  SKILLS="gstack"
  (( CONFIGS )) && for d in "$CONDUCT_SKILLS_SRC"/*/; do
    [[ -f "$d/SKILL.md" ]] && SKILLS+=" $(basename "$d")"
  done
fi
# gstack sub-skills wanted on top of the router. gstack's own relink would
# link all ~40; these are the ones actually used here. Same layout gstack
# uses (real dir, SKILL.md symlinked) so its relink, if ever run, agrees.
GSTACK_DEFAULT='browse setup-browser-cookies'
[[ "$CONFIGS_ROLE" == agent ]] && GSTACK_DEFAULT=browse
GSTACK_SKILLS="$(conf_get gstack_skills "$GSTACK_DEFAULT")"
SKILLS_DIR="$HOME/.claude/skills"

section "claude skills ($MODE) — components/{gstack,vault,conduct}.md"

# registry: source repo, clone url (empty = local-only), skill dir within repo
skill_repo() { case "$1" in
  gstack)        if [[ "$CONFIGS_ROLE" == agent ]]; then echo "$AGENT_REPO_HOME/gstack"; else echo "$HOME/git/gstack"; fi ;;
  *)             echo "${CONDUCT_SKILLS_SRC%/claude-conduct/skills}" ;;
esac; }
skill_url() { case "$1" in
  gstack)        echo "https://github.com/garrytan/gstack.git" ;;   # public: no auth, no YubiKey touch
  *)             if [[ "$CONFIGS_ROLE" == agent ]]; then conf_get configs_repo ''; else echo "git@github.com:hotpocket/.configs.git"; fi ;;
esac; }
skill_path() { case "$1" in
  gstack)  skill_repo gstack ;;                 # SKILL.md lives at the repo root
  *)       echo "$CONDUCT_SKILLS_SRC/$1" ;;
esac; }

# Everything this phase links out of the repos. A checkout that already has all
# of it is complete — no pull. Pulling costs a YubiKey PIN + touch per repo
# (ssh with the resident -sk key), so freshness is bought only when a wanted
# path is actually missing (the stale-clone failure the pull exists to fix:
# a pre-vault-digest claude-conduct left ~/bin/vault-digest unlinkable forever).
AGENTS_SRC="${CONDUCT_SKILLS_SRC%/skills}/agents"
VD_SRC="$CONDUCT_SKILLS_SRC/conduct/templates/vault-digest"
WANT_PATHS=(); (( CONFIGS )) && WANT_PATHS=("$VD_SRC" "$AGENTS_SRC")
for s in $SKILLS; do
  p="$(skill_path "$s")"; [[ -n "$p" ]] && WANT_PATHS+=("$p")
done

repo_stale() {             # dir -> 0 if a wanted path INSIDE dir is absent
  local dir="$1" p found=0
  for p in "${WANT_PATHS[@]}"; do
    [[ "$p" == "$dir"/* ]] || continue      # strictly inside; the repo root
    found=1                                 # itself is not evidence of anything
    [[ -e "$p" ]] || return 0
  done
  # No path inside this repo to test (gstack: the skill IS the repo root).
  # Nothing the kit consumes can go missing, so there is no staleness signal
  # and no reason to spend a YubiKey touch — third-party repos update by hand.
  (( found )) || return 1
  return 1
}

ensure_repo() {            # dir url  -> 0 if present after, 1 otherwise
  local dir="$1" url="$2" name; name="$(basename "$dir")"
  if [[ -d "$dir/.git" ]]; then
    if [[ "$name" == .configs && "$(conf_get component_configs_autopull no)" == yes ]]; then
      # configs-autopull alone moves it, to released commits only (components/configs-autopull.md)
      ok "repo $name present (moved only by configs-autopull)"
    elif (( INSTALL )) && [[ -n "$url" ]] && repo_stale "$dir"; then
      if github_card_transport --dir "$dir"; then
        warn "repo $name card-backed SSH pull belongs to the preamble / interactive shell — skipping in phase 08 (using as-is)"
        hint "run: git -C $dir pull --ff-only"
      elif card_free git -C "$dir" pull --ff-only --quiet 2>/dev/null; then
        ok "repo $name present (pulled — wanted path was missing)"
      else
        warn "repo $name present but not updated (offline / diverged) — using as-is"
      fi
    else
      ok "repo $name present"
    fi
    return 0
  fi
  if [[ -z "$url" ]]; then
    warn "repo $name missing and local-only (no remote to clone)"
    miss "claude-skills: $name is local-only — create/restore it manually at $dir"
    return 1
  fi
  warn "repo $name not cloned"
  if (( INSTALL )) && github_card_transport "$url"; then
    warn "repo $name card-backed SSH clone belongs to the preamble — skipping in phase 08"
    hint "run: profiles/workstation/preamble-github-auth.sh install"
    return 1
  fi
  do_or_say mkdir -p "$(dirname "$dir")"   # ~/git just needs to exist
  do_or_say card_free git clone "$url" "$dir"
  (( INSTALL )) || return 1                 # check mode: nothing cloned, don't assert
  [[ -d "$dir/.git" ]] || { miss "claude-skills: clone $url failed"; return 1; }
}

mkdir -p "$SKILLS_DIR"
declare -A REPO_DONE
for s in $SKILLS; do
  repo="$(skill_repo "$s")"; url="$(skill_url "$s")"; src="$(skill_path "$s")"
  [[ -n "$repo" ]] || { warn "unknown skill '$s' — skipping"; continue; }

  if [[ -z "${REPO_DONE[$repo]:-}" ]]; then
    if ensure_repo "$repo" "$url"; then REPO_DONE[$repo]=0; else REPO_DONE[$repo]=1; fi
  fi
  (( REPO_DONE[$repo] == 0 )) || { warn "skill '$s' unavailable (repo missing)"; continue; }

  link="$SKILLS_DIR/$s"
  if [[ -L "$link" && "$(readlink -f "$link")" == "$(readlink -f "$src")" ]]; then
    ok "skill '$s' linked"
  elif [[ ! -d "$src" ]]; then
    warn "skill '$s' source missing at $src"; miss "claude-skills: $s source absent at $src"
  else
    warn "skill '$s' not linked"
    do_or_say ln -sfnT "$src" "$link"   # -n keep, -f replace, -T treat link as the target name
  fi
done

# gstack sub-skills: Claude Code only discovers ~/.claude/skills/<name>/SKILL.md,
# so a skill inside the gstack link is invisible until it has its own entry.
if [[ " $SKILLS " == *" gstack "* && -d "$(skill_repo gstack)" ]]; then
  for s in $GSTACK_SKILLS; do
    if [[ "$CONFIGS_ROLE" == agent && "$s" == setup-browser-cookies ]]; then
      ok "configs_role=agent — personal browser cookie skill skipped"; continue
    fi
    src="$(skill_repo gstack)/$s/SKILL.md"; dir="$SKILLS_DIR/$s"; link="$dir/SKILL.md"
    if [[ ! -f "$src" ]]; then
      warn "gstack skill '$s' source missing at $src"; miss "claude-skills: gstack/$s absent"; continue
    fi
    if [[ -L "$link" && "$(readlink -f "$link")" == "$(readlink -f "$src")" ]]; then
      ok "gstack skill '$s' linked"
    else
      warn "gstack skill '$s' not linked"
      [[ -L "$dir" ]] && do_or_say rm -f "$dir"     # an old whole-dir symlink
      do_or_say mkdir -p "$dir"
      do_or_say ln -sfnT "$src" "$link"
    fi
  done
fi

# Subagent definitions. Model pins live in these files and nowhere else (the
# narrator's Fable pin is the load-bearing one), so an unlinked agent is a
# silent downgrade to whatever model the caller happened to be on — not an
# error anyone would see. Per-file because ~/.claude/agents holds a flat set
# of .md files; there is no per-agent directory to point at.
AGENTS_DIR="$HOME/.claude/agents"
if (( ! CONFIGS )); then
  :
elif [[ -d "$AGENTS_SRC" ]]; then
  [[ -d "$AGENTS_DIR" ]] || do_or_say mkdir -p "$AGENTS_DIR"
  for a in "$AGENTS_SRC"/*.md; do
    [[ -e "$a" ]] || continue
    name="$(basename "$a")"; link="$AGENTS_DIR/$name"
    if [[ -L "$link" && "$(readlink -f "$link")" == "$(readlink -f "$a")" ]]; then
      ok "agent '$name' linked"
    elif [[ -e "$link" && ! -L "$link" ]]; then
      # A real file here predates this loop and is the only copy of itself.
      # Overwriting it would delete the original, so say so and move on.
      warn "agent '$name' is a real file, not a link — move it into $AGENTS_SRC"
      miss "claude-skills: $name unmanaged at $link"
    else
      warn "agent '$name' not linked"
      do_or_say ln -sfnT "$a" "$link"
    fi
  done
else
  warn "claude-conduct/agents missing (subtree not present?)"
fi

# gstack's browse daemon is built with bun; the skill is useless without it.
# bun's official installer lands in ~/.bun/bin (the .configs bashrc adds it).
# Build it (and rebuild on repo updates: dist/.version records the HEAD sha the
# binaries were built from). Caught in the wild 2026-07-09: gstack cloned +
# linked but dist/browse never built → every downstream consumer (wbt chapter
# fetch) crashed with FileNotFoundError.
if [[ " $SKILLS " == *" gstack "* ]]; then
  gsdir="$(skill_repo gstack)"
  if command -v bun >/dev/null 2>&1 || [[ -x "$HOME/.bun/bin/bun" ]]; then
    ok "bun present (gstack browse daemon builds)"
  else
    warn "bun missing — gstack's browse daemon needs it to build"
    do_or_say bash -c 'curl -fsSL https://bun.sh/install | bash' || miss "claude-skills: bun install failed"
  fi
  # A bun installed just now is not on this shell's PATH yet.
  [[ -x "$HOME/.bun/bin/bun" ]] && export PATH="$HOME/.bun/bin:$PATH"
  if ! command -v bun >/dev/null 2>&1; then
    miss "claude-skills: gstack linked but 'bun' missing — build the browse daemon"
  elif [[ -d "$gsdir/.git" ]]; then
    built_sha="$(cat "$gsdir/browse/dist/.version" 2>/dev/null || true)"
    head_sha="$(git -C "$gsdir" rev-parse HEAD 2>/dev/null || true)"
    if [[ -x "$gsdir/browse/dist/browse" && -n "$head_sha" && "$built_sha" == "$head_sha" ]]; then
      ok "gstack browse daemon built (${head_sha:0:8})"
    else
      warn "gstack browse daemon missing or stale — building"
      if do_or_say bash -c "cd '$gsdir' && bun install && bun run build"; then
        ok "gstack browse daemon built"
      else
        miss "claude-skills: gstack browse build failed — cd $gsdir && bun install && bun run build"
      fi
    fi
  fi
fi

# gstack browse runs Playwright-managed Chromium. Two host-level traps
# (both hit 2026-07-16 on Ubuntu 26.04 — see components/gstack.md):
#   1. playwright < 1.61 has no ubuntu26.04 browser registry: `npx playwright
#      install` fails AND garbage-collects working cached browsers first.
#   2. Ubuntu 24.04+ sets kernel.apparmor_restrict_unprivileged_userns=1;
#      Playwright-downloaded browsers ship no AppArmor profile, so their
#      sandbox aborts at launch ("No usable sandbox!"). Ship them the same
#      unconfined+userns profile the google-chrome deb installs for itself.
if [[ " $SKILLS " == *" gstack "* ]]; then
  OS_VER="$(. /etc/os-release && echo "$VERSION_ID")"
  PW_MIN="$(grep -oP '"playwright":\s*"\^?1\.\K[0-9]+' "$(skill_repo gstack)/package.json" 2>/dev/null || true)"
  if [[ -n "$PW_MIN" && "${OS_VER%%.*}" -ge 26 && "$PW_MIN" -lt 61 ]]; then
    warn "gstack pins playwright 1.$PW_MIN (< 1.61) — browsers can't install on Ubuntu $OS_VER."
    warn "  Fix: bump to ^1.61 in ~/git/gstack/package.json, bun install, bun run build."
    warn "  NEVER 'npx playwright install' before bumping — it deletes cached browsers first."
    miss "claude-skills: gstack playwright pin 1.$PW_MIN too old for Ubuntu $OS_VER"
  fi

  if [[ "$(sysctl -n kernel.apparmor_restrict_unprivileged_userns 2>/dev/null)" == "1" ]]; then
    AA_FILE=/etc/apparmor.d/playwright-chrome
    AA_WANT=$(cat <<'EOF'
# Allow Playwright-managed Chromium builds to use unprivileged user
# namespaces for their sandbox (Ubuntu 24.04+ AppArmor restriction).
# Mirrors /etc/apparmor.d/chrome shipped by the google-chrome deb.

abi <abi/5.0>,
include <tunables/global>

profile playwright-chrome /home/*/.cache/ms-playwright/**/chrome{,-headless-shell} flags=(unconfined) {
  userns,
  @{exec_path} mr,

  # Site-specific additions and overrides. See local/README for details.
  include if exists <local/playwright-chrome>
}
EOF
)
    if [[ -f "$AA_FILE" && "$(cat "$AA_FILE")" == "$AA_WANT" ]]; then
      ok "playwright-chrome AppArmor profile present"
    else
      [[ -f "$AA_FILE" ]] \
        && warn "playwright-chrome AppArmor profile drifted — reconciling" \
        || warn "Playwright browsers blocked by AppArmor userns restriction — installing profile"
      if (( INSTALL )); then
        printf '%s\n' "$AA_WANT" | sudo tee "$AA_FILE" >/dev/null
        sudo apparmor_parser -r "$AA_FILE"
      fi
    fi
  fi
fi

# Browser downloads belong after the gstack build and existing AppArmor path.
if [[ "$(conf_get component_playwright_chromium no)" == yes ]]; then
  source "$KIT_DIR/components/playwright-chromium.sh" || exit 1
fi

# Shared vault-digest in ~/bin: the file-based vault reader used by the global
# SessionStart router (claude-orient) for repos you don't own (external vaults
# under ~/Documents/AgentMemory/<repo>). Owned repos carry their own copy in
# scripts/ via `/conduct init`. Canonical source is the conduct skill template.
if (( ! CONFIGS )); then
  :
elif [[ -f "$VD_SRC" ]]; then
  if [[ -L "$HOME/bin/vault-digest" \
        && "$(readlink -f "$HOME/bin/vault-digest")" == "$(readlink -f "$VD_SRC")" ]]; then
    ok "~/bin/vault-digest linked"
  else
    warn "~/bin/vault-digest not linked"
    do_or_say mkdir -p "$HOME/bin"
    do_or_say ln -sfnT "$VD_SRC" "$HOME/bin/vault-digest"
  fi
else
  warn "vault-digest template missing (claude-conduct subtree not present?)"
fi


# Codex (Sol) parity: .configs/setup.sh codex derives Codex's skills, MCP
# servers and hooks from what Claude has installed. Phase 06 runs .configs'
# install BEFORE this phase links Claude's skills, so it must run again here,
# after them, or a fresh box's Sol misses every skill linked above
# (ai-3090 2026-11-03). Path derived from the one .configs location above.
CONFIGS_SETUP="${CONDUCT_SKILLS_SRC%/claude-conduct/skills}/setup.sh"
# An agent box gets Codex from .configs' own agent installer, which applies the
# agent MCP allowlist and hook gate; plain `setup.sh codex` would bypass both.
if (( CONFIGS )) && [[ "$CONFIGS_ROLE" != agent && -x "$CONFIGS_SETUP" ]]; then
  section "codex parity ($MODE)"
  # The codex CLI installs to ~/.local/bin, which a fresh box's shell may not
  # have on PATH yet; without the CLI there is no Codex to give parity to.
  CODEX_PATH="$HOME/.local/bin:$PATH"
  if ! PATH="$CODEX_PATH" command -v codex >/dev/null 2>&1; then
    warn "codex CLI not installed — Codex parity skipped (rerun phase 08 after installing codex)"
  elif (( INSTALL )); then
    # Output, not an action: it is idempotent, and do_or_say would mark every
    # pass as a change so bootstrap could never converge.
    log "running .configs/setup.sh codex..."
    PATH="$CODEX_PATH" "$CONFIGS_SETUP" codex 2>&1 | extout
    if (( PIPESTATUS[0] != 0 )); then
      fail ".configs/setup.sh codex failed — Sol lacks Claude's skills/hooks"
      miss "claude-skills: .configs/setup.sh codex failed — rerun it"
      exit 1
    fi
  else
    do_or_say env PATH="$CODEX_PATH" "$CONFIGS_SETUP" codex
  fi
fi
