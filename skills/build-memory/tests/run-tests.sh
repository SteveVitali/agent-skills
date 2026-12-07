#!/usr/bin/env bash
# run-tests.sh — self-test for the build-memory scripts against three fixture repos.
#
# Copies each fixture into a temp dir, inits git, and exercises memory-root.sh,
# check-build-memory.sh, adr-index.sh and migrate-legacy-scratch.sh, asserting exit
# codes and expected files. Prints one PASS line per fixture. Runnable by self-review's
# verify step.
#
# Usage:   run-tests.sh
# Exit codes: 0 — all fixtures pass; 1 — a fixture failed.
# Compatible with bash 3.2+ (macOS default). Read-only outside its own temp dirs.

set -o pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$HERE/../scripts" && pwd)"
FAIL=0
# Hermetic: an operator's exported memory-root settings (e.g. a monorepo's BUILD_MEMORY_ROOT) must not leak in.
unset BUILD_MEMORY_ROOT BUILD_MEMORY_TICKETS BUILD_MEMORY_ADR AGENT_SCRATCH_DIR
say()  { printf '%s\n' "$*"; }
fail() { printf '  ✗ %s\n' "$*"; FAIL=1; }

tmp() { d="$(mktemp -d)"; printf '%s' "$d"; }
gitify() { ( cd "$1" && git init -q && git add -A && git -c user.email=t@t -c user.name=t commit -qm init ) >/dev/null 2>&1 || true; }

# ── Fixture 1: v2-clean ──────────────────────────────────────────────────────
test_clean() {
  local W; W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; gitify "$W"
  local ok=1
  # memory-root: committed after the marker is present
  local out root mode
  out="$(bash "$SCRIPTS/memory-root.sh" "$W")"
  mode="$(printf '%s' "$out" | sed -n 's/^mode=//p')"
  root="$(printf '%s' "$out" | sed -n 's/^root=//p')"
  [ "$mode" = "committed" ] || { fail "v2-clean: memory-root mode=$mode (want committed)"; ok=0; }
  [ "$root" = "$W/docs/build" ] || { fail "v2-clean: memory-root root=$root (want $W/docs/build)"; ok=0; }
  # validator clean
  bash "$SCRIPTS/check-build-memory.sh" "$W" >/dev/null 2>&1
  [ $? -eq 0 ] || { fail "v2-clean: check-build-memory did not exit 0"; ok=0; }
  # adr-index regenerates byte-identically
  local g; g="$(mktemp)"
  bash "$SCRIPTS/adr-index.sh" --check "$W/docs/adr" > "$g" 2>/dev/null
  cmp -s "$g" "$W/docs/adr/README.md" || { fail "v2-clean: adr-index not byte-identical to committed README"; ok=0; }
  rm -f "$g"
  [ "$ok" = 1 ] && say "PASS v2-clean"
}

# ── Fixture 2: v2-violations ─────────────────────────────────────────────────
test_violations() {
  local W; W="$(tmp)/repo"; cp -R "$HERE/v2-violations" "$W"; gitify "$W"
  local ok=1 out rc
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] || { fail "v2-violations: check exit=$rc (want 1)"; ok=0; }
  # each seeded violation must be named
  for kw in "filename" "sequence" "forward dependency" "skeleton" "orphan) status" "Revisit trigger" "secret-shaped"; do
    printf '%s' "$out" | grep -qF "$kw" || { fail "v2-violations: output missing '$kw'"; ok=0; }
  done
  # SK-15: the bolded done entry is now evaluated (reported), the off-enum status, the PR-pending row of a
  # Closed: run ledger, a readout without the guard sentence, a future date (warnings: no guards marker)
  for kw in "~ index: PHASE LOG marks T9 done" "~ ledger-value: LEDGER.md CURRENT STATE projectStatus 'IN-PROGRESS'" \
            "T2 still reads 'PR pending' but runs/T2.md is Closed:" "~ readout: 1 readout(s) predate the guard sentence" \
            "~ clock: LEDGER.md: 1 PHASE LOG lead date(s) later than the clock"; do
    printf '%s' "$out" | grep -qF "$kw" || { fail "v2-violations: output missing '$kw'"; ok=0; }
  done
  [ "$ok" = 1 ] && say "PASS v2-violations"
}

# ── Fixture 3: legacy-scratch ────────────────────────────────────────────────
test_legacy() {
  local W R; W="$(tmp)/repo"; R="$(tmp)/repo"
  cp -R "$HERE/legacy-scratch" "$W"; cp -R "$HERE/legacy-scratch" "$R"; gitify "$W"
  local ok=1 out rc mode
  # memory-root: scratch before migrate (no marker)
  mode="$(bash "$SCRIPTS/memory-root.sh" "$W" 2>/dev/null | sed -n 's/^mode=//p')"
  [ "$mode" = "scratch" ] || { fail "legacy: pre-migrate memory-root mode=$mode (want scratch)"; ok=0; }
  # validator: not a build-memory repo -> exit 2
  bash "$SCRIPTS/check-build-memory.sh" "$W" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 2 ] || { fail "legacy: pre-migrate check exit=$rc (want 2)"; ok=0; }
  # migrate --apply
  bash "$SCRIPTS/migrate-legacy-scratch.sh" --from "$W/.agents/scratch" --apply >/dev/null 2>&1 \
    || { fail "legacy: migrate --apply failed"; ok=0; }
  for f in runs/P19.2.md runs/P20.3.md runs/P19.3.md runs/P21.9.md runs/implement-spec_scratchpad.md; do
    [ -f "$W/docs/build/$f" ] || { fail "legacy: expected docs/build/$f after migrate"; ok=0; }
  done
  [ "$(find "$W" -name '*.log' | wc -l | tr -d ' ')" = "0" ] || { fail "legacy: logs not dropped"; ok=0; }
  for k in manifest memoryRoot round; do
    grep -qE "^$k:" "$W/docs/build/LEDGER.md" || { fail "legacy: LEDGER.md missing added key '$k'"; ok=0; }
  done
  grep -q "Migration rename mapping" "$W/docs/build/README.md" || { fail "legacy: mapping not written to README"; ok=0; }
  # byte-identity of moved files vs pristine reference
  cmp -s "$W/docs/build/runs/P19.2.md" "$R/.agents/scratch/implement-spec_P19.2.md" || { fail "legacy: P19.2 not byte-identical"; ok=0; }
  cmp -s "$W/docs/build/runs/P20.3.md" "$R/.agents/scratch/implement-spec_p20-3_20260909.md" || { fail "legacy: P20.3 not byte-identical"; ok=0; }
  cmp -s "$W/docs/build/tools/gen.sh" "$R/.agents/scratch/tools/gen.sh" || { fail "legacy: gen.sh not byte-identical"; ok=0; }
  # memory-root now committed (migrate wrote the marker)
  mode="$(bash "$SCRIPTS/memory-root.sh" "$W" 2>/dev/null | sed -n 's/^mode=//p')"
  [ "$mode" = "committed" ] || { fail "legacy: post-migrate memory-root mode=$mode (want committed)"; ok=0; }
  [ "$ok" = 1 ] && say "PASS legacy-scratch"
}

# ── memory-root edge cases (AC2) ─────────────────────────────────────────────
test_memory_root() {
  local W; W="$(tmp)/repo"; mkdir -p "$W"; gitify "$W"
  local ok=1 mode root
  local out rc
  out="$(bash "$SCRIPTS/memory-root.sh" "$W" 2>&1 >/dev/null)"
  mode="$(bash "$SCRIPTS/memory-root.sh" "$W" 2>/dev/null | sed -n 's/^mode=//p')"
  [ "$mode" = "scratch" ] || { fail "memory-root: bare repo mode=$mode (want scratch)"; ok=0; }
  printf '%s' "$out" | grep -qF "mode=scratch (BUILD_MEMORY_ROOT unset" || { fail "memory-root: scratch mode is not stated on stderr"; ok=0; }
  # 0.5.4 (BM-ROOT-03): a BUILD_MEMORY_ROOT naming a missing dir is an error, never a silent root
  out="$(BUILD_MEMORY_ROOT=/opt/mem-missing-$$ bash "$SCRIPTS/memory-root.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -qF "which does not exist" && ! printf '%s' "$out" | grep -q '^root='; } \
    || { fail "memory-root: BUILD_MEMORY_ROOT on a missing dir exit=$rc (want 2, no root= line)"; ok=0; }
  root="$(BUILD_MEMORY_ROOT=/opt/mem-missing-$$ bash "$SCRIPTS/memory-root.sh" --allow-missing "$W" 2>/dev/null | sed -n 's/^root=//p')"
  [ "$root" = "/opt/mem-missing-$$" ] || { fail "memory-root: --allow-missing root=$root (want /opt/mem-missing-$$)"; ok=0; }
  mkdir -p "$W/mem"
  root="$(BUILD_MEMORY_ROOT="$W/mem" bash "$SCRIPTS/memory-root.sh" "$W" | sed -n 's/^root=//p')"
  [ "$root" = "$W/mem" ] || { fail "memory-root: BUILD_MEMORY_ROOT override root=$root (want $W/mem)"; ok=0; }
  [ "$ok" = 1 ] && say "PASS memory-root"
}

# ── adr-index: edit-one-title-changes-one-row (AC4) ──────────────────────────
test_adr_index() {
  local A; A="$(mktemp -d)/adr"; cp -R "$HERE/v2-clean/docs/adr" "$A"
  local ok=1
  # add a second valid ADR so "exactly one row" is observable
  cat > "$A/ADR-002-second.md" <<'EOF'
# ADR-002: Second decision

- **Status:** Accepted
- **Date:** 2026-09-09
- **Ticket:** T2
- **Requirement ids:** BM-DEMO-02

## Context
x
## Decision
y
## Consequences
z
## Alternatives considered
none
## Revisit trigger
revisit when x changes
EOF
  bash "$SCRIPTS/adr-index.sh" "$A" >/dev/null
  local before after
  before="$(mktemp)"; cp "$A/README.md" "$before"
  # regen is idempotent
  bash "$SCRIPTS/adr-index.sh" "$A" >/dev/null
  cmp -s "$before" "$A/README.md" || { fail "adr-index: not idempotent"; ok=0; }
  # edit exactly ADR-002's title
  sed -i.bak 's/^# ADR-002: Second decision/# ADR-002: Renamed decision/' "$A/ADR-002-second.md"; rm -f "$A/ADR-002-second.md.bak"
  bash "$SCRIPTS/adr-index.sh" "$A" >/dev/null
  after="$(mktemp)"; cp "$A/README.md" "$after"
  local changed; changed="$(diff "$before" "$after" | grep -cE '^[<>]')"
  [ "$changed" = "2" ] || { fail "adr-index: title edit changed $changed lines (want 2 = one row)"; ok=0; }
  rm -f "$before" "$after"
  # SK-21: the header forms in use — an em-dash title, a Phase field, plain bullets, an appended Superseded line,
  # a `|` inside a value — are parsed; the legacy (0.4.0) rendering is kept behind --legacy
  printf '# ADR-003 — Em-dash title\n\n- **Status:** Accepted\n- **Phase:** P7.1\n\n## Revisit trigger\nx\n' > "$A/ADR-003-em.md"
  printf '# ADR-004: Plain bullets\n\n- Status: accepted (scoped | narrow)\n- Phase / ticket: P8.2 — wiring\n\n## Revisit trigger\nx\n\nStatus: Superseded by ADR-003 (2026-09-30)\n' > "$A/ADR-004-plain.md"
  bash "$SCRIPTS/adr-index.sh" --check "$A" > "$A/new.txt"
  grep -qF '| [ADR-003](ADR-003-em.md) | Em-dash title | P7.1 | Accepted |' "$A/new.txt" || { fail "adr-index: em-dash title / Phase field not parsed"; ok=0; }
  grep -qF '| [ADR-004](ADR-004-plain.md) | Plain bullets | P8.2 — wiring | Superseded by ADR-003 (2026-09-30) |' "$A/new.txt" || { fail "adr-index: plain bullets / Phase / ticket / Superseded line not parsed"; ok=0; }
  bash "$SCRIPTS/adr-index.sh" --check --legacy "$A" | grep -qF '| [ADR-003](ADR-003-em.md) | — | — | Accepted |' || { fail "adr-index: --legacy does not reproduce the 0.4.0 rendering"; ok=0; }
  # an index the 0.4.0 generator wrote is a warning, not a violation; a hand edit is still a violation
  local W; W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; cp "$A/ADR-003-em.md" "$W/docs/adr/"
  bash "$SCRIPTS/adr-index.sh" --check --legacy "$W/docs/adr" > "$W/docs/adr/README.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qF "was generated by the pre-0.5.0 parser"; } || { fail "adr-index: a legacy-generated index is not a warning (exit=$rc)"; ok=0; }
  printf 'hand edit\n' >> "$W/docs/adr/README.md"
  bash "$SCRIPTS/check-build-memory.sh" "$W" >/dev/null 2>&1; [ $? -eq 1 ] || { fail "adr-index: a hand-edited index is no longer a violation"; ok=0; }
  [ "$ok" = 1 ] && say "PASS adr-index"
}

# ── Fixture 4: v2-legacy-ledger — pre-0.3.0 shapes still validate (SK-14, SK-18) ──
test_legacy_ledger() {
  local W; W="$(tmp)/repo"; cp -R "$HERE/v2-legacy-ledger" "$W"; gitify "$W"
  local ok=1 out rc
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { fail "v2-legacy-ledger: check exit=$rc (want 0 — legacy content only warns)"; ok=0; }
  for kw in "'| PRIOR'" "returnPass is not" "older regions exceed 2 KiB" "D-T2-2 (kind P" ; do
    printf '%s' "$out" | grep -qF "$kw" || { fail "v2-legacy-ledger: output missing warning '$kw'"; ok=0; }
  done
  printf '%s' "$out" | grep -qF "D-T2-3 (kind P" && { fail "v2-legacy-ledger: scheduled P row D-T2-3 was flagged"; ok=0; }
  [ "$ok" = 1 ] && say "PASS v2-legacy-ledger"
}

# ── Fixture 5: v2-guards-violations — the guards marker turns BM-LEDGER-08 into failures ──
test_guards() {
  local W; W="$(tmp)/repo"; cp -R "$HERE/v2-guards-violations" "$W"; gitify "$W"
  local ok=1 out rc
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] || { fail "v2-guards-violations: check exit=$rc (want 1)"; ok=0; }
  for kw in "over the 12 KiB budget" "> 256 B" "'| PRIOR'" "not a PHASE LOG heading" "guards marker: on"; do
    printf '%s' "$out" | grep -qF "$kw" || { fail "v2-guards-violations: output missing '$kw'"; ok=0; }
  done
  # SK-07/SK-15: stale orient text fails under the marker; SK-04: a run ledger created after the marker needs Harness:
  for kw in ".agents/scratch/demo-build-ledger.md" \
            "- ledger-stale: LEDGER.md orient region (line 7) carries the stale token '.agents/scratch'" \
            "- ledger-stale: LEDGER.md orient region (line 7) carries the stale token 'gitignored'" \
            "- harness: runs/T1.md has no 'Harness: <harness>/<model-id>/<tier>' header line"; do
    printf '%s' "$out" | grep -qF -- "$kw" || { fail "v2-guards-violations: output missing '$kw'"; ok=0; }
  done
  # SK-03: 7-column GATE DECISIONS — an off-vocabulary kind and an unscoped pre-authorization fail
  for kw in "GATE DECISIONS kind 'decided' is not one of" "a pre-authorization row lacks expires:"; do
    printf '%s\n' "$out" | grep -E '^    - gate: LEDGER.md line [0-9]+: ' | grep -qF "$kw" \
      || { fail "v2-guards-violations: output missing violation '$kw'"; ok=0; }
  done
  # the same tree without the marker only warns
  grep -v 'build-memory-guards' "$W/docs/build/README.md" > "$W/r.tmp" && mv "$W/r.tmp" "$W/docs/build/README.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { fail "v2-guards-violations: without the marker exit=$rc (want 0)"; ok=0; }
  printf '%s\n' "$out" | grep -E '^    ~ gate: LEDGER.md line [0-9]+: ' | grep -qF "a pre-authorization row lacks expires:" \
    || { fail "v2-guards-violations: without the marker the pre-authorization row is not a warning"; ok=0; }
  [ "$ok" = 1 ] && say "PASS v2-guards-violations"
}

# ── LEDGER variants on v2-clean: harness slot, seed + DONE warnings, Status-line readouts ──
edit() { awk "$2" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }   # edit <file> <awk program>
test_ledger_variants() {
  local ok=1 W L out rc
  # harness: accepted only between round and updatedAt (SK-14)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '/^updatedAt:/ {print "harness:         claude-code/model-x/manual"} {print}'
  bash "$SCRIPTS/check-build-memory.sh" "$W" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 0 ] || { fail "variants: harness in its slot exit=$rc (want 0)"; ok=0; }
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '{print} /^projectStatus:/ {print "harness:         claude-code/model-x/manual"}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "out of order"; } || { fail "variants: harness out of its slot not rejected (exit=$rc)"; ok=0; }
  # a seed ledger with a non-pre-authorization GATE DECISIONS row warns "pre-answered gate?" (SK-22)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '/— T1 done —/ {next} {print} /^\|---\|---\|---\|---\|---\|---\|$/ && !d {print "| 2026-09-09 | T2 | G1 | all | \"proceed\" | pre-answered |"; d=1}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "pre-answered gate?" || { fail "variants: seed with a GATE DECISIONS answer not warned"; ok=0; }
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '/— T1 done —/ {next} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "pre-answered gate?" && { fail "variants: empty seed GATE DECISIONS was warned"; ok=0; }
  # DONE without a signed GATE-ACCEPT readout warns; a SIGNED Status line clears it (SK-20)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '{sub(/^projectStatus:[[:space:]]+IN_PROGRESS/, "projectStatus:   DONE")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "GATE-ACCEPT.md is missing or not signed" || { fail "variants: DONE without GATE-ACCEPT not warned"; ok=0; }
  mkdir -p "$W/docs/build/readouts"
  sed -e 's/^Status: PENDING/Status: SIGNED/' "$HERE/../templates/READOUT.md" > "$W/docs/build/readouts/GATE-ACCEPT.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "GATE-ACCEPT.md is missing or not signed" && { fail "variants: signed GATE-ACCEPT still warned"; ok=0; }
  # SK-03: a 7-column GATE DECISIONS table — valid kinds pass silently; an off-vocabulary kind and a
  # pre-authorization without expires:/voided-by: warn (no guards marker); a 6-column table is not judged
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '/^## RETURN PASS/ {
    print "### Round 2"; print ""
    print "| date | ticket | gate | item | answer (verbatim) | consequence | kind |"
    print "|---|---|---|---|---|---|---|"
    print "| 2026-09-10T01:00:00Z | T2 | G1 | budget | \"yes, release it\" (chat) | recorder: budget released | decision |"
    print "| 2026-09-10T01:05:00Z | T2 | G1 | G1.2 | \"pre-approved: G1.2 only\" (chat) | recorder: G1.2 | pre-authorization · expires: T3 · voided-by: any new item |"
    print "| 2026-09-10T01:06:00Z | T2 | CI | #7 web | \"waive web on #7\" (chat) | recorder: waived | waiver |"
    print ""
  } {print}'
  sed -e 's/| recorder: G1.2 | pre-authorization · expires: T3 · voided-by: any new item |/| recorder: G1.2 · expires: T3 · voided-by: any new item | pre-authorization |/' "$L" > "$L.tmp" && mv "$L.tmp" "$L"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qE '^    [-~] gate: LEDGER.md line'; } \
    || { fail "variants: a valid 7-column GATE DECISIONS table was flagged (exit=$rc)"; printf '%s\n' "$out" | sed 's/^/      /'; ok=0; }
  edit "$L" '{print} /^\| 2026-09-10T01:06:00Z/ {
    print "| 2026-09-10T02:00:00Z | T2 | G1 | all | \"approve everything\" (chat) | recorder: blanket | pre-authorization |"
    print "| 2026-09-10T02:01:00Z | T2 | G1 | G1.3 | \"I wonder if we should\" (chat) | recorder: hedge | maybe |"
  }'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { fail "variants: 7-column gate rows failed without the guards marker (exit=$rc)"; ok=0; }
  printf '%s' "$out" | grep -qF "a pre-authorization row lacks expires:" || { fail "variants: unscoped pre-authorization not warned"; ok=0; }
  printf '%s' "$out" | grep -qF "kind 'maybe' is not one of" || { fail "variants: off-vocabulary kind not warned"; ok=0; }
  # a PENDING readout from templates/READOUT.md is not read as PASSED (its Status comment lists the values)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; mkdir -p "$W/docs/build/readouts"
  cp "$HERE/../templates/READOUT.md" "$W/docs/build/readouts/GATE-G1.md"
  printf '| D-T2-9 | gated by GATE-G1 | pending | GATE-G1 | readout | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"
  bash "$SCRIPTS/check-build-memory.sh" "$W" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 0 ] || { fail "variants: a PENDING template readout was read as PASSED (exit=$rc)"; ok=0; }
  [ "$ok" = 1 ] && say "PASS ledger-variants"
}

# ── SK-15 tree-mode truth checks and honest reporting (enum, vacuous, budgets, nextTicket, index, clock,
#    JSON identity), SK-04/05/07/12/21 tree checks — each fails against 0.4.0 ──────────────────────────
test_truth() {
  local ok=1 W L out rc j1 j2
  # vacuous: every done entry unparseable → exit 3, never a quiet pass
  W="$(tmp)/repo"; cp -R "$HERE/v2-vacuous" "$W"; gitify "$W"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" --json "$W/r.json" 2>&1)"; rc=$?
  { [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -qF "vacuous: LEDGER.md: 2 PHASE LOG 'done' entr(y/ies) but only 0 parse"; } \
    || { fail "truth: v2-vacuous exit=$rc (want 3)"; ok=0; }
  grep -qE '"phase-log-done":\{"candidates":2,"evaluated":0\}' "$W/r.json" && grep -q '"exit":3' "$W/r.json" \
    || { fail "truth: vacuous counts/exit not in the JSON"; ok=0; }
  # the bolded legacy shape parses (markup stripped) and is evaluated
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '{sub(/— T1 done —/, "— **T1 seed-schema done** —")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" --json "$W/r.json" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && grep -qE '"phase-log-done":\{"candidates":1,"evaluated":1\}' "$W/r.json"; } || { fail "truth: bolded done entry not evaluated (exit=$rc)"; ok=0; }
  # CURRENT STATE vocabularies: warn without the marker, fail with it
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '{sub(/^projectStatus:[[:space:]]+IN_PROGRESS/, "projectStatus:   IN-PROGRESS"); sub(/^round:[[:space:]]+1/, "round:           one"); sub(/^autonomy:[[:space:]]+checkpoint/, "autonomy:        yolo")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | grep -c '~ ledger-value:')" = "3" ]; } || { fail "truth: off-vocabulary values not warned (exit=$rc)"; ok=0; }
  printf '<!-- build-memory-guards: 1 -->\n' >> "$W/docs/build/README.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF -- "- ledger-value: LEDGER.md CURRENT STATE projectStatus 'IN-PROGRESS' is not one of"; } || { fail "truth: off-enum projectStatus does not fail under the marker (exit=$rc)"; ok=0; }
  # nextTicket must be the lowest chain row not landed (warn)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '{sub(/^nextTicket:[[:space:]]+T2/, "nextTicket:      T1")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; printf '%s' "$out" | grep -qF -- "nextTicket 'T1' is not the lowest chain row that has not landed ('T2'" || { fail "truth: stale nextTicket not warned"; ok=0; }
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$HERE/v2-clean" 2>&1)"; printf '%s' "$out" | grep -qF -- "is not the lowest chain row" && { fail "truth: a correct nextTicket was warned"; ok=0; }
  # SK-05: a second close repair in the round with blockedOn empty warns
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  printf -- '- 2026-09-09 — T1 repair — close: BUILD_INDEX row missing (worker x, interrupted)\n- 2026-09-10 — T2 repair — close: PHASE LOG entry missing (worker x)\n' >> "$L"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; printf '%s' "$out" | grep -qF -- "2 'repair — close:' entries in the current PHASE LOG region but blockedOn is empty" || { fail "truth: two close repairs not warned"; ok=0; }
  # stale orient text: paths resolve against the repo or the memory root; a repo can add tokens and retire a default
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"; printf '# spec\n' > "$W/docs/spec.md"
  mkdir -p "$W/docs/build/tools/record_policy"
  edit "$L" '/^## CURRENT STATE/ {print "> - Was gitignored; history in `runs/T1.md`; see `docs/old/plan.md`; the Codex hand-off is closed."; print ""} {print}'
  printf 'Codex hand-off   # a repo token\n!gitignored\n' > "$W/docs/build/tools/record_policy/stale_tokens.txt"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "names 1 repo path(s) that do not exist (docs/old/plan.md)" || { fail "truth: stale path not reported (or runs/T1.md not resolved under the memory root)"; ok=0; }
  printf '%s' "$out" | grep -qF "carries the stale token 'Codex hand-off'" || { fail "truth: a repo stale token not reported"; ok=0; }
  printf '%s' "$out" | grep -qF "stale token 'gitignored'" && { fail "truth: '!gitignored' did not retire the default"; ok=0; }
  # BUILD_INDEX shape: column count, duplicate seq, vocabulary (warnings)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"
  printf '| 01 | T2 | ticket | demo/t2 | #2 | demo/t1 | 2026-09-09 | — | a|b | done-ish | runs/T2.md |\n' >> "$W/docs/build/BUILD_INDEX.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  for kw in "1 row(s) do not have the header's column count" "1 duplicate seq value(s)"; do
    printf '%s' "$out" | grep -qF "$kw" || { fail "truth: BUILD_INDEX '$kw' not warned"; ok=0; }
  done
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"
  printf '| 02 | T2 | ticket | demo/t2 | #2 | demo/t1 | 2026-09-09 | — | — | ran-it | runs/T2.md |\n' >> "$W/docs/build/BUILD_INDEX.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; printf '%s' "$out" | grep -qF -- "1 live-verification value(s) outside live-executed" || { fail "truth: off-vocabulary live verification not warned"; ok=0; }
  # the clock in tree mode: a future record date warns; future-ok exempts
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  printf -- '- 2026-09-12 — T2 blocked — waiting\n' >> "$L"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" --now 2026-09-10T00:00:00Z 2>&1)"; printf '%s' "$out" | grep -qF -- "1 PHASE LOG lead date(s) later than the clock 2026-09-10 (first: line" || { fail "truth: future PHASE LOG date not warned"; ok=0; }
  edit "$L" '{sub(/— T2 blocked — waiting/, "— T2 blocked — waiting (future-ok: scheduled: the window opens 09-12)")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" --now 2026-09-10T00:00:00Z 2>&1)"; printf '%s' "$out" | grep -qF -- "lead date(s) later than the clock" && { fail "truth: future-ok did not exempt"; ok=0; }
  # V13: chain rows outside a numbered round banner warn (v2-clean predates banners)
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$HERE/v2-clean" 2>&1)"; printf '%s' "$out" | grep -qF -- "2 chain row(s) are not under a numbered '### Round <n>' banner" || { fail "truth: unbannered chain rows not warned"; ok=0; }
  # orient probe (BM-ORIENT-01): over 48 KiB warns
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"
  edit "$L" '/^## CURRENT STATE/ { for (i = 0; i < 700; i++) printf "> padding line %03d of the orient region, which the recipe reads whole every session\n", i } {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; printf '%s' "$out" | grep -qF -- "orient recipe reads" || { fail "truth: orient probe over 48 KiB not warned"; ok=0; }
  # BM-TEST-01: a tracked test that pins a living record warns living-pin?
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; mkdir -p "$W/tests"
  printf 'def test_next():\n    text = open("docs/build/LEDGER.md").read()\n    assert "nextTicket:      T2" in text\n' > "$W/tests/test_state.py"
  printf 'def test_schema():\n    assert open("docs/build/LEDGER.md").read().count("## CURRENT STATE") == 1\n' > "$W/tests/test_shape.py"
  gitify "$W"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "living-pin?: tests/test_state.py:3 reads a living build record" || { fail "truth: living-record pin not warned"; ok=0; }
  printf '%s' "$out" | grep -qF "tests/test_shape.py" && { fail "truth: an invariant test was flagged"; ok=0; }
  # JSON identity: a unique default path per run, --json honoured, schema/input/summary.exit
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; gitify "$W"
  j1="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1 | sed -n 's/^  JSON: //p')" & j2="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1 | sed -n 's/^  JSON: //p')"; wait
  j1="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1 | sed -n 's/^  JSON: //p')"
  { [ -n "$j1" ] && [ -n "$j2" ] && [ "$j1" != "$j2" ] && [ "$j1" != /tmp/build-memory-check.json ]; } || { fail "truth: the default JSON path is not unique per run ('$j1' '$j2')"; ok=0; }
  bash "$SCRIPTS/check-build-memory.sh" "$W" --json "$W/out/r.json" >/dev/null 2>&1
  { grep -q '"schema":"build-memory-check/2"' "$W/out/r.json" && grep -qE '"input":\{"repo":"[^"]+","commit":"[0-9a-f]{40}","dirty":false,"input_digest":"[0-9a-f]{64}"' "$W/out/r.json" \
    && grep -q '"summary":{"violations":0,"warnings":[0-9]*,"exit":0}' "$W/out/r.json" && grep -q '"severity":"warning","file":' "$W/out/r.json"; } \
    || { fail "truth: --json report lacks schema / input identity / summary.exit / diagnostics"; ok=0; }
  [ "$ok" = 1 ] && say "PASS truth-checks"
}

# ── 0.5.1 — fixes from seeding SIG Round 11 (SEED-02a/02c/15); each assertion fails against 0.5.0 ──
test_051() {
  local ok=1 W L M out rc tok
  # the JSON report keeps every field under its own key: an empty file/obligation/evidence never shifts the
  # message (bash `read` merged adjacent tab separators — SIG L3); an unwritable --json path exits 2 (SIG L2)
  W="$(tmp)/repo"; cp -R "$HERE/v2-violations" "$W"; gitify "$W"
  bash "$SCRIPTS/check-build-memory.sh" "$W" --json "$W/r.json" >/dev/null 2>&1
  grep -q '"message":""' "$W/r.json" && { fail "0.5.1 report: a diagnostic has an empty message (a field shifted)"; ok=0; }
  for kw in '"file":"docs/tickets/00_MANIFEST.md","obligation":"","evidence":"","message":"4 chain row(s) are not under' \
            '"obligation":"T9","evidence":"","message":"PHASE LOG marks T9 done' \
            '"obligation":"","evidence":"T2","message":"ticket 01_T1__seed-schema.md depends on T2'; do
    grep -qF -- "$kw" "$W/r.json" || { fail "0.5.1 report: a field is not under its own key ($kw)"; ok=0; }
  done
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$HERE/v2-clean" --json /dev/null/nope/r.json 2>&1)"; rc=$?
  { [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -qF "cannot write report to /dev/null/nope/r.json"; } \
    || { fail "0.5.1 report: an unwritable --json path exit=$rc (want 2)"; ok=0; }
  # a run ledger is Closed: only by a dated stamp in its header — `- **Closed:** none.` in a body section
  # (deferrals closed) is not a close (SEED-02a)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"
  printf '| 02 | T2 | ticket | demo/t2 | PR pending | demo/t1 | 2026-09-09 | — | — | n-a | runs/T2.md |\n' >> "$W/docs/build/BUILD_INDEX.md"
  printf '# T2 — run ledger\n\n- **Spec / Base / Branch / Config:** x\n\n## Deferrals opened / closed\n- **Opened:** none.\n- **Closed:** none.\n' > "$W/docs/build/runs/T2.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "runs/T2.md is Closed:" && { fail "0.5.1 closed: a body 'Closed: none.' line was read as a closed run ledger"; ok=0; }
  edit "$W/docs/build/runs/T2.md" '{print} /^- \*\*Spec/ {print "- **Closed:** 2026-09-09T12:00:00Z"}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "T2 still reads 'PR pending' but runs/T2.md is Closed:" || { fail "0.5.1 closed: a dated header Closed: stamp was not read"; ok=0; }
  # V2: only an explicit gate-cell token takes a row out of the nextTicket order (SIG audit_current_state.py;
  # SEED-15) — a skip word in the scope/title never does
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"; M="$W/docs/tickets/00_MANIFEST.md"
  edit "$M" '{sub(/\| wire the consumers \| — \|/, "| wire the deferred parser layers; drop the unused shims | — |")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  printf '%s' "$out" | grep -qF "is not the lowest chain row" && { fail "0.5.1 V2: a skip word in the scope cell took T2 out of the order"; ok=0; }
  edit "$L" '{sub(/^nextTicket:[[:space:]]+T2/, "nextTicket:      DONE")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
  { printf '%s' "$out" | grep -qF "nextTicket 'DONE' is not the lowest chain row that has not landed ('T2'" \
    && printf '%s' "$out" | grep -qF "row T2 says 'deferred' outside its gate cell"; } || { fail "0.5.1 V2: a prose-only skip word was honoured (or not explained)"; ok=0; }
  for tok in 'superseded-by(T2a, T2b)' 'superseded-by-split' 'deferred(D-T2-1)' 'unused'; do
    W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"; M="$W/docs/tickets/00_MANIFEST.md"
    edit "$M" '{sub(/\| wire the consumers \| — \|/, "| wire the consumers | — · '"$tok"' |")} {print}'
    edit "$L" '{sub(/^nextTicket:[[:space:]]+T2/, "nextTicket:      DONE")} {print}'
    out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"
    printf '%s' "$out" | grep -qE "is not the lowest chain row|bare word in the gate cell" && { fail "0.5.1 V2: the gate-cell token '$tok' did not skip T2 silently"; ok=0; }
  done
  # legacy: a bare word in the gate cell still skips, with a warning naming the token (old manifests keep working)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; L="$W/docs/build/LEDGER.md"; M="$W/docs/tickets/00_MANIFEST.md"
  edit "$M" '{sub(/\| wire the consumers \| — \|/, "| wire the consumers | superseded by T2a/T2b |")} {print}'
  edit "$L" '{sub(/^nextTicket:[[:space:]]+T2/, "nextTicket:      DONE")} {print}'
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qF "is not the lowest chain row" \
    && printf '%s' "$out" | grep -qF "~ manifest: chain row(s) T2 ('superseded') are out of the nextTicket order only by a bare word in the gate cell"; } \
    || { fail "0.5.1 V2: a legacy bare gate-cell word is not 'skip + warn' (exit=$rc)"; ok=0; }
  [ "$ok" = 1 ] && say "PASS 0.5.1-fixes"
}

# ── SK-04/SK-17/SK-21 under the guards marker: new files must comply, older ones only warn ──
test_new_files() {
  local ok=1 W out rc
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; printf '# demo spec\n' > "$W/docs/spec.md"; gitify "$W"
  mkdir -p "$W/docs/build/readouts"
  printf '# GATE-G1 readout\nStatus: PENDING\n\n## Criterion (verbatim)\nx\n' > "$W/docs/build/readouts/GATE-G1.md"   # predates the marker
  ( cd "$W" && git add -A && git -c user.email=t@t -c user.name=t commit -qm old ) >/dev/null 2>&1
  printf '<!-- build-memory-guards: 1 -->\n' >> "$W/docs/build/README.md"
  ( cd "$W" && git add -A && git -c user.email=t@t -c user.name=t commit -qm guards ) >/dev/null 2>&1
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qF "~ readout: 1 readout(s) predate the guard sentence" && printf '%s' "$out" | grep -qF "~ harness: 1 run ledger(s) have no 'Harness:'"; } \
    || { fail "new-files: files older than the marker did not stay warnings (exit=$rc)"; printf '%s\n' "$out" | sed 's/^/      /'; ok=0; }
  printf '# GATE-G2 readout\nStatus: PENDING\n' > "$W/docs/build/readouts/GATE-G2.md"
  printf '# T2 — run ledger\n- **Spec / Base / Branch / Config:** x\n' > "$W/docs/build/runs/T2.md"
  printf '# Decision two\n\n- Owner: me\n\n## Revisit trigger\nnever\n' > "$W/docs/adr/ADR-002-two.md"; bash "$SCRIPTS/adr-index.sh" "$W/docs/adr" >/dev/null
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  for kw in "- readout: readouts/GATE-G2.md lacks the guard sentence" "- harness: runs/T2.md has no 'Harness:" "- adr: ADR-002-two.md: an ADR index cell reads '—'"; do
    printf '%s' "$out" | grep -qF -- "$kw" || { fail "new-files: '$kw' not a violation"; ok=0; }
  done
  [ "$rc" -eq 1 ] || { fail "new-files: exit=$rc (want 1)"; ok=0; }
  { printf 'Harness: devin-desktop/swe-2-high/manual\n'; cat "$W/docs/build/runs/T2.md"; } > "$W/t" && mv "$W/t" "$W/docs/build/runs/T2.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; printf '%s' "$out" | grep -qF -- "runs/T2.md has no" && { fail "new-files: a Harness: line did not satisfy BM-HARNESS-01"; ok=0; }
  [ "$ok" = 1 ] && say "PASS new-files"
}

# ── SK-25: planning-ledger freshness (V14) ────────────────────────────────────
test_planning() {
  local ok=1 W P out rc
  W="$(tmp)/repo"; mkdir -p "$W/docs"; P="$W/docs/research-ledger.md"
  cat > "$P" <<'EOR'
# demo — research & design ledger

## CURRENT STATE

```
projectStatus:   IN_PROGRESS
nextUnit:        A2
lastCompleted:   A1
blockedOn:       (nothing)
pauseRequested:  false
round:           1
updatedAt:       2026-09-30T18:00:00Z
```

## A. Ground truth

| id | item | owner | status | evidence |
|---|---|---|---|---|
| A1 | read the code | R | done | research/01_code.md |
| A2 | read the data | R | done | research/02_data.md |
| A3 | design | D | open | |

## Change log
- 2026-09-30T17:00:00Z — ledger created.
- 2026-09-30T18:00:00Z — A1 done.
- 2026-09-30T18:25:00Z — A2 done.
EOR
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" --planning docs/research-ledger.md 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] || { fail "planning: a stale CURRENT STATE passed (exit=$rc)"; ok=0; }
  for kw in "updatedAt 2026-09-30T18:00:00Z is older than the newest change-log stamp 2026-09-30T18:25:00Z" \
            "lastCompleted 'A1' is not the newest done row named in the change log" "nextUnit 'A2' is already a done row"; do
    printf '%s' "$out" | grep -qF "$kw" || { fail "planning: output lacks '$kw'"; ok=0; }
  done
  edit "$P" '{sub(/^nextUnit:[[:space:]]+A2/, "nextUnit:        A3"); sub(/^lastCompleted:[[:space:]]+A1/, "lastCompleted:   A2"); sub(/^updatedAt:.*/, "updatedAt:       2026-09-30T18:25:00Z")} {print}'
  bash "$SCRIPTS/check-build-memory.sh" "$W" --planning docs/research-ledger.md >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 0 ] || { fail "planning: a fresh CURRENT STATE failed (exit=$rc)"; ok=0; }
  bash "$SCRIPTS/check-build-memory.sh" "$W" --planning docs/nope.md >/dev/null 2>&1; [ $? -eq 2 ] || { fail "planning: a missing ledger is not exit 2"; ok=0; }
  [ "$ok" = 1 ] && say "PASS planning-v14"
}

# ── history mode (SK-16): tests/history/build.sh ──────────────────────────────
test_history() { bash "$HERE/history/build.sh" || FAIL=1; }

# ── Template golden checks (SK-13, SK-14, SK-17..SK-20, SK-22) ──────────────────
test_templates() {
  local T="$HERE/../templates" DS="$HERE/../../decompose-spec/SKILL.md" LAY="$HERE/../layout.md" ok=1 f
  # SK-13: no bare date placeholder anywhere in templates/
  grep -rnE '<date>|<ISO date>' "$T" >/dev/null && { fail "templates: a bare <date> placeholder remains"; ok=0; }
  # SK-17: the guard sentence is in every readout-bearing template
  for f in READOUT.md GATE.md HUMAN.md tail/GATE-ACCEPT.md; do
    tr '\n' ' ' < "$T/$f" | sed -E 's/[[:space:]>]+/ /g' | grep -qF "an agent must not sign or assume silence is approval" \
      || { fail "templates: $f lacks the guard sentence"; ok=0; }
  done
  for kw in "**Owner:**" "**Scheduled:**" "**Withheld until done:**" "**Deferrals so far:**"; do
    grep -qF "$kw" "$T/HUMAN.md" || { fail "templates: HUMAN.md lacks $kw"; ok=0; }
  done
  grep -qE '^Status: PENDING' "$T/READOUT.md" || { fail "templates: READOUT.md lacks the Status line"; ok=0; }
  # SK-18: contract header + operating clauses; manifest operating rules + round banner; DEFERRALS rule 5
  for kw in "**Production mutations:**" "**Size budget:**" "## Operating clauses" "layer: engineered"; do
    grep -qF "$kw" "$T/ticket.md" || { fail "templates: ticket.md lacks '$kw'"; ok=0; }
  done
  grep -qE '^## Operating rules' "$T/MANIFEST.md" || { fail "templates: MANIFEST.md lacks ## Operating rules"; ok=0; }
  grep -qE '^### Round 1 ' "$T/MANIFEST.md" || { fail "templates: MANIFEST.md lacks a round banner"; ok=0; }
  grep -qF "5. **Human work is scheduled" "$T/DEFERRALS.md" || { fail "templates: DEFERRALS.md lacks rule 5"; ok=0; }
  # SK-14: LEDGER seed — PHASE LOG — Round 1 last, 7-column GATE DECISIONS with no rows, harness slot
  [ "$(grep -E '^## ' "$T/LEDGER.md" | tail -1)" = "## PHASE LOG — Round 1" ] || { fail "templates: LEDGER.md last heading is not '## PHASE LOG — Round 1'"; ok=0; }
  grep -qF "| date | ticket | gate | item | answer (verbatim) | consequence | kind |" "$T/LEDGER.md" || { fail "templates: LEDGER.md GATE DECISIONS is not 7-column"; ok=0; }
  [ "$(awk '/^## GATE DECISIONS/{f=1;next} /^## /{f=0} f && /^\|/' "$T/LEDGER.md" | wc -l | tr -d ' ')" = "2" ] || { fail "templates: LEDGER.md seed GATE DECISIONS is not empty"; ok=0; }
  grep -qE '^harness:' "$T/LEDGER.md" || { fail "templates: LEDGER.md lacks the harness slot"; ok=0; }
  grep -qF "| evidence | harness |" "$T/BUILD_INDEX.md" || { fail "templates: BUILD_INDEX.md lacks the harness column"; ok=0; }
  # SK-19: matrix columns appended; verdict vocabulary; two sums
  head -1 "$T/COVERAGE_MATRIX.csv" | grep -qE ',note,required_domain,achieved_domain,owed_legs,accepted_scope$' || { fail "templates: COVERAGE_MATRIX.csv columns not appended"; ok=0; }
  for kw in "MET-ENGINEERED" "WAIVED" "owed_legs"; do grep -qF "$kw" "$T/tail/CAP.1__capstone-gap-analysis.md" || { fail "templates: CAP.1 lacks $kw"; ok=0; }; done
  for kw in "*engineering closed*" "*requirement satisfied*"; do grep -qF "$kw" "$T/tail/CAP.3__capstone-closure.md" || { fail "templates: CAP.3 lacks $kw"; ok=0; }; done
  grep -qF "never raises a verdict" "$T/tail/GATE-ACCEPT.md" || { fail "templates: GATE-ACCEPT lacks the scoped-acceptance rule"; ok=0; }
  # SK-20: every tail file has a live-read AC; the minimal tail keeps GATE-ACCEPT (layout + decompose-spec)
  for f in "$T"/tail/*.md; do grep -qF '*(live-read)*' "$f" || { fail "templates: $(basename "$f") lacks a (live-read) AC"; ok=0; }; done
  grep -qF '`tail=minimal` (default: `CAP.1`, `CAP.3`, `GATE-ACCEPT`, `DOC`' "$LAY" || { fail "layout: minimal tail does not include GATE-ACCEPT"; ok=0; }
  # SK-22: decompose-spec — minimal default incl. GATE-ACCEPT; never pre-answer; scheduled human rows; round banner
  grep -qF "'minimal' (default" "$DS" || { fail "decompose-spec: tail default is not minimal"; ok=0; }
  grep -qF "CAP.1, CAP.3, GATE-ACCEPT, DOC" "$DS" || { fail "decompose-spec: minimal tail lacks GATE-ACCEPT"; ok=0; }
  for kw in "Never pre-answer a gate" "HUMAN rows are scheduled like tickets" "round banner" "## Operating rules"; do
    grep -qF "$kw" "$DS" || { fail "decompose-spec: lacks '$kw'"; ok=0; }
  done
  # the worker baseline: decompose-spec asks before partitioning, and the ledger seed records the worker
  for kw in "claude-code/claude-opus-5-5[1m]/high" "Confirm the worker before partitioning" "<confirmed|assumed>"; do
    grep -qF "$kw" "$DS" || { fail "decompose-spec: lacks '$kw'"; ok=0; }
  done
  grep -qE '^dispatchTarget:.*worker=<harness>/<model-id>/<effort> · window=<tokens> · <confirmed\|assumed>' "$T/LEDGER.md" \
    || { fail "templates: LEDGER.md dispatchTarget does not record the worker"; ok=0; }
  # forward-referenced rule ids cited by the templates resolve in layout.md
  for id in BM-CLOCK-01 BM-CI-01 BM-STATUS-01 BM-VERDICT-01 BM-PROD-01 BM-TEST-01 BM-HARNESS-01 BM-ORIENT-01 BM-LEDGER-08 BM-TAIL-04 BM-COMPAT-06; do
    grep -qF "$id" "$LAY" || { fail "layout: rule id $id is cited but not defined"; ok=0; }
  done
  [ "$ok" = 1 ] && say "PASS templates"
}

# ── A seed instantiated from the templates validates clean under the guards marker ──
test_seed_from_templates() {
  local T="$HERE/../templates" W ok=1 out rc
  W="$(tmp)/repo"; mkdir -p "$W/docs/build/logs" "$W/docs/build/readouts" "$W/docs/tickets" "$W/docs/adr"
  { cat "$T/build-README.md"; printf '<!-- build-memory-guards: 1 -->\n'; } > "$W/docs/build/README.md"
  cp "$T/LEDGER.md" "$W/docs/build/LEDGER.md"; cp "$T/BUILD_INDEX.md" "$W/docs/build/BUILD_INDEX.md"
  cp "$T/READOUT.md" "$W/docs/build/readouts/_TEMPLATE.md"
  printf '*\n!.gitignore\n' > "$W/docs/build/logs/.gitignore"
  sed -e 's/`01_<ID>__<slug>\.md`/`01_T1__demo.md`/' "$T/MANIFEST.md" > "$W/docs/tickets/00_MANIFEST.md"
  sed -e 's/<ID>/T1/g' "$T/ticket.md" > "$W/docs/tickets/01_T1__demo.md"
  cp "$T/ticket.md" "$W/docs/tickets/_TEMPLATE.md"; cp "$T/DEFERRALS.md" "$W/docs/tickets/DEFERRALS.md"
  cp "$T/adr-TEMPLATE.md" "$W/docs/adr/_TEMPLATE.md"; bash "$SCRIPTS/adr-index.sh" "$W/docs/adr" >/dev/null 2>&1
  gitify "$W"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { fail "seed-from-templates: check exit=$rc (want 0)"; printf '%s\n' "$out" | sed 's/^/      /'; ok=0; }
  printf '%s' "$out" | grep -qF "(0 warning(s))" || { fail "seed-from-templates: a fresh seed raised warnings"; printf '%s\n' "$out" | sed 's/^/      /'; ok=0; }
  [ "$ok" = 1 ] && say "PASS seed-from-templates"
}

# ── Clock: migrate records the UTC date in any local timezone (SK-13) ──────────
test_clock_tz() {
  local ok=1 tz W want
  for tz in Pacific/Kiritimati Pacific/Pago_Pago; do
    W="$(tmp)/repo"; cp -R "$HERE/legacy-scratch" "$W"; gitify "$W"
    want="$(date -u +%Y-%m-%d)"
    TZ="$tz" bash "$SCRIPTS/migrate-legacy-scratch.sh" --from "$W/.agents/scratch" --apply >/dev/null 2>&1 \
      || { fail "clock: migrate --apply failed under TZ=$tz"; ok=0; continue; }
    grep -q "migrate\` on $want\." "$W/docs/build/README.md" \
      || grep -q "migrate\` on $(date -u +%Y-%m-%d)\." "$W/docs/build/README.md" \
      || { fail "clock: migrate under TZ=$tz did not record the UTC date $want"; ok=0; }
  done
  [ "$ok" = 1 ] && say "PASS clock-tz"
}

# ── Fixture: v2-reqcov — non-literal spec ids and the literal requirement index (OF-21) ──
test_reqcov() {
  local W B ok=1 out rc
  W="$(tmp)/repo"; cp -R "$HERE/v2-reqcov" "$W"; gitify "$W"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { fail "v2-reqcov: clean check exit=$rc (want 0)"; ok=0; }
  printf '%s' "$out" | grep -qE 'reqcov|reqindex' && { fail "v2-reqcov: range/continuation/list ids drew a reqcov or reqindex finding"; ok=0; }
  # seeded defects: a range row, an unknown id, a twice-indexed id, an owner that is no ticket, an unindexed stamp
  B="$(tmp)/repo"; cp -R "$HERE/v2-reqcov" "$B"
  printf '%s\n' '| `BM-ENG-1…4` | T4 |' '| `BM-NOPE-9` | T3 |' '| `BM-STATE-3` | T4 |' '| `BM-ENG-2` | T9 |' > "$B/rows.tmp"
  awk -v F="$B/rows.tmp" '{ print } /^\| `BM-ENG-3` \| T4 \|$/ { while ((getline l < F) > 0) print l }' "$B/docs/tickets/00_MANIFEST.md" > "$B/m.tmp" \
    && mv "$B/m.tmp" "$B/docs/tickets/00_MANIFEST.md"; rm -f "$B/rows.tmp"
  sed 's/^BM-HYP-2, BM-ENG-3\.$/BM-HYP-2, BM-ENG-3, BM-ENG-4./' "$B/docs/tickets/04_T4__engine-and-hypotheses.md" > "$B/t.tmp" \
    && mv "$B/t.tmp" "$B/docs/tickets/04_T4__engine-and-hypotheses.md"
  gitify "$B"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$B" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] || { fail "v2-reqcov: seeded check exit=$rc (want 1)"; ok=0; }
  for kw in "'BM-ENG-1…4' is not exactly one literal requirement id" "BM-NOPE-9 (line" "lists BM-STATE-3 twice" \
            "names owner 'T9'" "stamps BM-ENG-4 but the manifest index assigns it to 'nothing'"; do
    printf '%s' "$out" | grep -qF "$kw" || { fail "v2-reqcov: output missing '$kw'"; ok=0; }
  done
  [ "$ok" = 1 ] && say "PASS v2-reqcov"
}

say "build-memory self-test"
# ── 0.5.3: an OPEN DEFERRALS row scoped to a PASSED gate fails, except GATE-ACCEPT (the accepted-deviations gate,
#    whose signed deviations stay dispositioned-but-OPEN by design) ─────────────────────────────────────────────

# ── Fixture 4: v2-positional-status — the two DEFERRALS status parsers agree ──
# (HYGIENE.1/REQ-MEM-3: check-build-memory.sh now takes the FIRST canonical token in the
# last cell — positional semantics identical to check-backlog.sh. The fixture's kind-P rows
# surface each script's owed-set through observable output: this script's rule-5 warnings vs
# check-backlog's "missing" issues. D-T9-1/-5/-7 (DONE/WONTFIX/ACCEPTED-SKELETON-led cells
# carrying OPEN/DONE prose or a passed-gate citation) must be silent under both.)
test_positional_status() {
  local W; W="$(tmp)/repo"; cp -R "$HERE/v2-positional-status" "$W"; gitify "$W"
  local ok=1 out rc warned missing
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { fail "positional: check-build-memory exit=$rc (want 0 — warnings only)"; ok=0; }
  warned="$(printf '%s\n' "$out" | sed -n 's/^.*DEFERRALS row \(D-[A-Za-z0-9.-]*\) (kind P, still owed).*/\1/p' | sort | tr '\n' ' ')"
  [ "$warned" = "D-T9-2 D-T9-3 D-T9-8 D-T9-9 " ] \
    || { fail "positional: kind-P owed set = '$warned' (want 'D-T9-2 D-T9-3 D-T9-8 D-T9-9 ')"; ok=0; }
  printf '%s' "$out" | grep -qF "references GATE-G1" \
    && { fail "positional: DONE-led D-T9-7 citing PASSED GATE-G1 was flagged as OPEN"; ok=0; }
  printf '%s' "$out" | grep -qF "orphan) status" \
    && { fail "positional: an orphan-status violation fired"; ok=0; }
  # the sibling parser (reconcile-build/check-backlog.sh) must read the same owed set
  local BLOG="$SCRIPTS/../../reconcile-build/scripts/check-backlog.sh"
  if [ -f "$BLOG" ]; then
    out="$(bash "$BLOG" "$W/docs/build/BACKLOG.csv" "$W/docs/build" "$W/docs/tickets" 2>&1)"; rc=$?
    [ "$rc" -eq 1 ] || { fail "positional: check-backlog exit=$rc (want 1 — unhomed fixture rows)"; ok=0; }
    missing="$(printf '%s\n' "$out" | sed -n 's/^.*missing: \(D-[A-Za-z0-9.-]*\) is owed.*/\1/p' | sort | tr '\n' ' ')"
    [ "$missing" = "D-T9-2 D-T9-3 D-T9-8 D-T9-9 " ] \
      || { fail "positional: check-backlog owed set = '$missing' (want 'D-T9-2 D-T9-3 D-T9-8 D-T9-9 ')"; ok=0; }
  else
    fail "positional: check-backlog.sh not found at $BLOG"; ok=0
  fi
  [ "$ok" = 1 ] && say "PASS v2-positional-status"
}

test_passed_gate_deferrals() {
  local ok=1 W out rc
  # a phase gate keeps the check: PASSED GATE-G1 + an OPEN row naming it is a violation
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; mkdir -p "$W/docs/build/readouts"
  sed -e 's/^Status: PENDING/Status: PASSED/' "$HERE/../templates/READOUT.md" > "$W/docs/build/readouts/GATE-G1.md"
  printf '| D-T2-9 | gated by GATE-G1 | pending | GATE-G1 | readout | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "an OPEN DEFERRALS row references GATE-G1 whose readout says PASSED"; } \
    || { fail "passed-gate: an OPEN row scoped to a PASSED GATE-G1 was not a violation (exit=$rc)"; ok=0; }
  # GATE-ACCEPT is exempt: PASSED GATE-ACCEPT + an OPEN accepted-deviation row naming it passes
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; mkdir -p "$W/docs/build/readouts"
  sed -e 's/^Status: PENDING/Status: PASSED/' "$HERE/../templates/READOUT.md" > "$W/docs/build/readouts/GATE-ACCEPT.md"
  printf '| D-T2-9 | accepted deviation signed at GATE-ACCEPT | by design | GATE-ACCEPT | readout | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qF "references GATE-ACCEPT whose readout says PASSED"; } \
    || { fail "passed-gate: an OPEN row naming a PASSED GATE-ACCEPT was flagged (exit=$rc)"; ok=0; }
  # the gate id is matched as a whole token: a PASSED GATE-G4 / GATE-G28 / GATE-G1 is not named by a row that
  # names GATE-G43, GATE-G40, GATE-G28j or GATE-G10 (D- and DF- rows alike) …
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; mkdir -p "$W/docs/build/readouts"
  for gg in GATE-G4 GATE-G28 GATE-G1; do sed -e 's/^Status: PENDING/Status: PASSED/' "$HERE/../templates/READOUT.md" > "$W/docs/build/readouts/$gg.md"; done
  printf '| D-T2-9 | gated by GATE-G43 | pending | GATE-G43 | readout | none | OPEN |\n| D-T2-8 | see GATE-G28j | pending | GATE-G28j | readout | none | OPEN |\n| DF-T2-7 (V) | gated by GATE-G40 and GATE-G10 | pending | GATE-G40 and GATE-G10 | readout | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qF "whose readout says PASSED"; } \
    || { fail "passed-gate: a row naming GATE-G43/G28j/G40/G10 was matched to PASSED GATE-G4/G28/G1 (exit=$rc)"; printf '%s\n' "$out" | grep -F 'readout says PASSED' | head -4; ok=0; }
  # … while the exact id still matches, at the end of a sentence or in a list (`GATE-G4.`, `GATE-G28,`)
  printf '| D-T3-1 | closes at the gate | pending | closes at GATE-G4. | readout | none | OPEN |\n| DF-T3-2 (V) | then ship | pending | GATE-G28, then ship | readout | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "references GATE-G4 whose readout says PASSED" && printf '%s' "$out" | grep -qF "references GATE-G28 whose readout says PASSED" \
    && ! printf '%s' "$out" | grep -qF "references GATE-G1 whose"; } \
    || { fail "passed-gate: an exact GATE-G4. / GATE-G28, mention was not matched, or GATE-G1 was (exit=$rc)"; ok=0; }
  # a DONE row whose status cell holds an escaped `\|` is DONE, not split into an OPEN-led fragment (BM-INDEX-01)
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; mkdir -p "$W/docs/build/readouts"
  sed -e 's/^Status: PENDING/Status: PASSED/' "$HERE/../templates/READOUT.md" > "$W/docs/build/readouts/GATE-G4.md"
  printf '| D-T4-1 | gated by GATE-G4 | x | y | z | w | DONE 2026-09-30 — see `a\\|b` (was: OPEN) |\n| DF-T4-2 (V) | gated by GATE-G4 | x | y | z | w | DONE 2026-09-30 — `p\\|q` (was: OPEN) |\n' >> "$W/docs/tickets/DEFERRALS.md"
  out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qF "whose readout says PASSED"; } \
    || { fail "passed-gate: a DONE row with an escaped pipe in its status cell read as OPEN (exit=$rc)"; ok=0; }
  # a row is scoped to a gate by its `unblocked by` cell (its exit), located by the table header as in rule 5.
  # pg4: a fresh v2-clean repo with a PASSED GATE-G4 readout (its DEFERRALS table is headed `| id | … | unblocked by | … |`)
  pg4() { W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; mkdir -p "$W/docs/build/readouts"
    sed -e 's/^Status: PENDING/Status: PASSED/' "$HERE/../templates/READOUT.md" > "$W/docs/build/readouts/GATE-G4.md"; }
  pgrun() { out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)"; rc=$?; }
  # the PASSED gate only in `unblocked by` of an OPEN row → violation (D- and DF- rows alike)
  pg4; printf '| D-T5-1 | live leg | needs the stage | GATE-G4 | rerun | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"; pgrun
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "an OPEN DEFERRALS row references GATE-G4 whose readout says PASSED"; } \
    || { fail "passed-gate: an OPEN row whose 'unblocked by' names PASSED GATE-G4 was not a violation (exit=$rc)"; ok=0; }
  pg4; printf '| DF-T5-2 (V) | live leg | needs the stage | the operator at GATE-G4 | rerun | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"; pgrun
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "an OPEN DEFERRALS row references GATE-G4 whose readout says PASSED"; } \
    || { fail "passed-gate: an OPEN DF- row whose 'unblocked by' names PASSED GATE-G4 was not a violation (exit=$rc)"; ok=0; }
  # … and an escaped `\|` in an earlier cell does not shift the column away from it (BM-INDEX-01)
  pg4; printf '| D-T5-3 | reads `a\\|b` | x | GATE-G4 | rerun | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"; pgrun
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "an OPEN DEFERRALS row references GATE-G4 whose readout says PASSED"; } \
    || { fail "passed-gate: an escaped pipe in the item cell hid GATE-G4 in 'unblocked by' (exit=$rc)"; ok=0; }
  # the PASSED gate named only in the item, why-deferred or status cell of an OPEN row → no violation
  pg4; printf '| D-T5-4 | found during the GATE-G4 review | x | REC.1 | rerun | none | OPEN |\n| DF-T5-5 (V) | live leg | GATE-G4 passed without it | R9.2 | rerun | none | OPEN |\n| DF-T5-6 (V) | live leg | x | R9.3 | rerun | none | OPEN — 2026-09-30 re-scoped after GATE-G4 (was: GATE-G4) |\n' >> "$W/docs/tickets/DEFERRALS.md"; pgrun
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qF "whose readout says PASSED"; } \
    || { fail "passed-gate: an OPEN row naming PASSED GATE-G4 only in item/why/status was flagged (exit=$rc)"; printf '%s\n' "$out" | grep -F 'readout says PASSED' | head -2; ok=0; }
  # a DONE row naming the PASSED gate in `unblocked by` → no violation (positional status)
  pg4; printf '| D-T5-7 | live leg | x | GATE-G4 | rerun | none | DONE 2026-09-30 (rerun green) — was: OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"; pgrun
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qF "whose readout says PASSED"; } \
    || { fail "passed-gate: a DONE row whose 'unblocked by' names PASSED GATE-G4 was flagged (exit=$rc)"; ok=0; }
  # token boundary in the narrowed cell: GATE-G43 in `unblocked by` does not name PASSED GATE-G4
  pg4; printf '| D-T5-8 | live leg | x | GATE-G43 | rerun | none | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"; pgrun
  { [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -qF "whose readout says PASSED"; } \
    || { fail "passed-gate: GATE-G43 in 'unblocked by' was matched to PASSED GATE-G4 (exit=$rc)"; ok=0; }
  # a table with no `unblocked by` column keeps the whole-row match (legacy layouts are not loosened)
  pg4; printf '\n| id | item | notes | status |\n|---|---|---|---|\n| D-T5-9 | live leg | found during the GATE-G4 review | OPEN |\n' >> "$W/docs/tickets/DEFERRALS.md"; pgrun
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "an OPEN DEFERRALS row references GATE-G4 whose readout says PASSED"; } \
    || { fail "passed-gate: an OPEN row naming PASSED GATE-G4 in a table without 'unblocked by' was not a violation (exit=$rc)"; ok=0; }
  [ "$ok" = 1 ] && say "PASS passed-gate-deferrals"
}

# ── DEFERRALS ids with any uppercase prefix (bm_deferral_rows): tree mode judges `DF-R8.10-4 (V)` rows as it
# judges `D-` rows — ids unique, a canonical status, rule 5, no OPEN row on a PASSED gate, no future date. Only
# a table headed `| id |` admits a non-`D-` prefix, so a stray `| BL-12 |` cross-reference row is not a deferral.
test_deferral_ids() {
  local ok=1 W out rc D
  dfx() { W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; D="$W/docs/tickets/DEFERRALS.md"; }
  chk() { out="$(bash "$SCRIPTS/check-build-memory.sh" "$W" --now 2026-10-01T00:00:00Z 2>&1)"; rc=$?; }
  dfx; printf '| DF-T1-2 (V) | a | b | c | d | e | OPEN |\n| DF-T1-2 (V) | a2 | b | c | d | e | OPEN |\n' >> "$D"; chk
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "duplicate DEFERRALS id 'DF-T1-2 (V)'"; } || { fail "deferral-ids: duplicate DF- id not a violation (exit=$rc)"; ok=0; }
  dfx; printf '| DF-T1-3 (F) | a | b | c | d | e | MAYBE |\n' >> "$D"; chk
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "DEFERRALS row DF-T1-3 (F) has an invalid (orphan) status 'MAYBE'"; } || { fail "deferral-ids: DF- orphan status not a violation (exit=$rc)"; ok=0; }
  dfx; printf '\n| id | item | why deferred | unblocked by | how to verify | proxy now | kind | status |\n|---|---|---|---|---|---|---|---|\n| DF-T2-9 | sign | operator only | the operator | readout | none | P | OPEN |\n' >> "$D"; chk
  printf '%s' "$out" | grep -qF "DEFERRALS row DF-T2-9 (kind P, still owed) has no owner:/trigger:" || { fail "deferral-ids: unscheduled DF- P row not warned (exit=$rc)"; ok=0; }
  dfx; mkdir -p "$W/docs/build/readouts"; sed -e 's/^Status: PENDING/Status: PASSED/' "$HERE/../templates/READOUT.md" > "$W/docs/build/readouts/GATE-G1.md"
  printf '| DF-T2-8 (V) | gated by GATE-G1 | pending | GATE-G1 | readout | none | OPEN |\n' >> "$D"; chk
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "an OPEN DEFERRALS row references GATE-G1 whose readout says PASSED"; } || { fail "deferral-ids: OPEN DF- row on a PASSED gate not a violation (exit=$rc)"; ok=0; }
  dfx; printf '| DF-T2-7 (V) | a | b | c | d | e | DONE 2026-12-24 (rerun) — was: OPEN |\n' >> "$D"; chk
  printf '%s' "$out" | grep -qF "DEFERRALS.md: 1 status date(s) later than the clock 2026-10-01" || { fail "deferral-ids: future DF- status date not warned (exit=$rc)"; ok=0; }
  # a hand-kept table split by a blank line or a stray prose line stays one table (its header governs)
  dfx; printf '  a stray continuation line\n\n| DF-T3-1 (V) | a | b | c | d | e | MAYBE |\n' >> "$D"; chk
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "DEFERRALS row DF-T3-1 (V) has an invalid (orphan) status"; } || { fail "deferral-ids: a DF- row after a blank line was not judged (exit=$rc)"; ok=0; }
  # guards: a well-formed DF- row is clean; a non-deferral `| BL-12 |` row outside an `| id |` table is not judged
  dfx; printf '| DF-T2-6 (V) | a | b | c | d | e | DONE 2026-09-30 (rerun) — was: OPEN |\n\n| backlog | note |\n|---|---|\n| BL-12 | cross-reference, no status |\n' >> "$D"; chk
  [ "$rc" -eq 0 ] || { fail "deferral-ids: a clean DF- row or a stray BL- row outside an id table failed (exit=$rc)"; printf '%s\n' "$out" | grep -E '^    [-~]' | head -5; ok=0; }
  [ "$ok" = 1 ] && say "PASS deferral-ids"
}

# ── monorepo layout (0.5.4, BM-ROOT-03): build memory in a subproject, selected by BUILD_MEMORY_ROOT ──
# tests/v2-monorepo = a monorepo root (its own docs/, no build memory) + sub/proj/docs/{build,tickets,adr}
# (v2-clean with toplevel-relative manifest/memoryRoot values). Every assertion here failed against 0.5.3.
mono_diags() { printf '%s\n' "$1" | grep -E '^    [-~] |^  [✓✗]'; }   # the diagnostics, minus repo path + JSON lines
test_monorepo() {
  local W P ok=1 out rc root R F MR="sub/proj/docs/build"
  W="$(tmp)/repo"; cp -R "$HERE/v2-monorepo" "$W"; gitify "$W"; P="$(cd "$W" && pwd -P)"
  # memory-root: unset → loud error naming the subproject root (0.5.3 silently fell back to scratch)
  out="$(cd "$W" && bash "$SCRIPTS/memory-root.sh" 2>&1)"; rc=$?
  { [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -qF "    $MR" && ! printf '%s' "$out" | grep -q '^mode='; } \
    || { fail "monorepo: memory-root without BUILD_MEMORY_ROOT exit=$rc (want 3 naming $MR)"; ok=0; }
  root="$(cd "$W" && AGENT_SCRATCH_DIR="$W/.scratch" bash "$SCRIPTS/memory-root.sh" 2>/dev/null | sed -n 's/^mode=//p')"
  [ "$root" = "scratch" ] || { fail "monorepo: an explicit AGENT_SCRATCH_DIR did not choose scratch ($root)"; ok=0; }
  # relative BUILD_MEMORY_ROOT resolves against the toplevel, from any cwd; --paths derives tickets/adr from it
  out="$(cd "$W/sub" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/memory-root.sh" --paths)"; rc=$?
  for kw in "mode=committed" "root=$P/$MR" "project=$P/sub/proj" "docs=$P/sub/proj/docs" "tickets=$P/sub/proj/docs/tickets" "adr=$P/sub/proj/docs/adr"; do
    printf '%s\n' "$out" | grep -qxF "$kw" || { fail "monorepo: memory-root --paths lacks '$kw' (exit=$rc)"; ok=0; }
  done
  out="$(cd "$W" && BUILD_MEMORY_ROOT="$MR" BUILD_MEMORY_TICKETS=sub/proj/contracts bash "$SCRIPTS/memory-root.sh" --paths)"
  printf '%s\n' "$out" | grep -qxF "tickets=$P/sub/proj/contracts" || { fail "monorepo: BUILD_MEMORY_TICKETS override not honoured"; ok=0; }
  (cd "$W" && BUILD_MEMORY_ROOT="$MR" BUILD_MEMORY_TICKETS=other/tickets bash "$SCRIPTS/memory-root.sh" --paths >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 2 ] || { fail "monorepo: a tickets override outside the project dir exit=$rc (want 2)"; ok=0; }
  (cd "$W" && BUILD_MEMORY_ROOT=sub/nope/docs/build bash "$SCRIPTS/memory-root.sh" >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 2 ] || { fail "monorepo: memory-root on a missing BUILD_MEMORY_ROOT exit=$rc (want 2)"; ok=0; }

  # validator, tree mode: from the toplevel ('.') it needs the root; with it, every spelling validates the subproject
  out="$(cd "$W" && bash "$SCRIPTS/check-build-memory.sh" . 2>&1)"; rc=$?
  { [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -qF "hint: committed build memory lives in a subdir" && printf '%s' "$out" | grep -qF "    $MR"; } \
    || { fail "monorepo: check '.' without the root exit=$rc (want 2 + a hint naming $MR)"; ok=0; }
  out="$(cd "$W" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" . 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qF "check-build-memory: $P/sub/proj"; } || { fail "monorepo: check '.' with BUILD_MEMORY_ROOT exit=$rc (want 0)"; printf '%s\n' "$out" | sed 's/^/      /' | head -12; ok=0; }
  printf '%s' "$out" | grep -qF "sub/proj/docs/tickets/00_MANIFEST.md" && { fail "monorepo: a toplevel-relative manifest path was reported stale"; ok=0; }
  (cd "$W/sub" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 0 ] || { fail "monorepo: check from a subdir cwd with BUILD_MEMORY_ROOT exit=$rc (want 0)"; ok=0; }
  bash "$SCRIPTS/check-build-memory.sh" "$W/sub/proj" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 0 ] || { fail "monorepo: check <project dir> exit=$rc (want 0)"; ok=0; }
  (cd "$W" && bash "$SCRIPTS/check-build-memory.sh" --memory-root "$MR" >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 0 ] || { fail "monorepo: check --memory-root exit=$rc (want 0)"; ok=0; }
  BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" "$HERE/v2-clean" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 0 ] || { fail "monorepo: an exported BUILD_MEMORY_ROOT hijacked an explicit repo_root (exit=$rc)"; ok=0; }
  (cd "$W" && BUILD_MEMORY_ROOT=sub/nope/docs/build bash "$SCRIPTS/check-build-memory.sh" . >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 2 ] || { fail "monorepo: check on a missing BUILD_MEMORY_ROOT exit=$rc (want 2)"; ok=0; }

  # the same fixture under sub/proj reports exactly the flat repo's diagnostics (labels relative to the project)
  for F in v2-violations v2-guards-violations; do
    R="$(tmp)/flat"; cp -R "$HERE/$F" "$R"; gitify "$R"
    M="$(tmp)/mono"; mkdir -p "$M/sub/proj"; cp -R "$HERE/$F/docs" "$M/sub/proj/docs"; printf 'root\n' > "$M/README.md"; gitify "$M"
    a="$(mono_diags "$(bash "$SCRIPTS/check-build-memory.sh" "$R" 2>&1)")"
    b="$(mono_diags "$(cd "$M" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" . 2>&1)")"
    [ -n "$a" ] && [ "$a" = "$b" ] || { fail "monorepo: $F under sub/proj reports differently from the flat repo"; diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | sed 's/^/      /' | head -10; ok=0; }
  done

  # history mode: --staged and --range judge the subproject's records, with project-relative labels
  F="$W/$MR/../tickets/DEFERRALS.md"
  printf '| D-T2-9 | monorepo append | n/a | T2 | n/a | none | OPEN |\n' >> "$F"
  printf 'more root docs\n' >> "$W/docs/README.md"
  ( cd "$W" && git add -A ) >/dev/null 2>&1
  (cd "$W" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" . --staged >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 0 ] || { fail "monorepo: --staged clean append exit=$rc (want 0)"; ok=0; }
  ( cd "$W" && git -c user.email=t@t -c user.name=t commit -qm append ) >/dev/null 2>&1
  grep -v 'D-T2-9' "$F" > "$F.t" && mv "$F.t" "$F"; ( cd "$W" && git add -A ) >/dev/null 2>&1
  out="$(cd "$W" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" . --staged 2>&1)"; rc=$?
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF "row-annotate [removed] docs/tickets/DEFERRALS.md:" && printf '%s' "$out" | grep -qF "in $P/sub/proj"; } \
    || { fail "monorepo: --staged row removal exit=$rc (want 1, labelled docs/tickets/DEFERRALS.md)"; printf '%s\n' "$out" | sed 's/^/      /' | head -8; ok=0; }
  ( cd "$W" && git -c user.email=t@t -c user.name=t commit -qm remove ) >/dev/null 2>&1
  (cd "$W" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" . --range HEAD~2..HEAD~1 >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 0 ] || { fail "monorepo: --range over the append exit=$rc (want 0)"; ok=0; }
  (cd "$W" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" . --range HEAD~1..HEAD >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 1 ] || { fail "monorepo: --range over the removal exit=$rc (want 1)"; ok=0; }

  # guards marker: "created after the marker" reads git history from the subproject (git log --relative)
  printf '<!-- build-memory-guards: 1 -->\n' >> "$W/$MR/README.md"
  ( cd "$W" && git add -A && git -c user.email=t@t -c user.name=t commit -qm guards ) >/dev/null 2>&1
  printf '# T2 run\n' > "$W/$MR/runs/T2.md"
  out="$(cd "$W" && BUILD_MEMORY_ROOT="$MR" bash "$SCRIPTS/check-build-memory.sh" . 2>&1)"; rc=$?
  { [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qF -- "- harness: runs/T2.md has no 'Harness:" && ! printf '%s' "$out" | grep -qF -- "- harness: runs/T1.md"; } \
    || { fail "monorepo: guards — only the run ledger created after the marker should fail (exit=$rc)"; printf '%s\n' "$out" | sed 's/^/      /' | head -8; ok=0; }

  # planning mode: docs/… paths resolve under the memory root's docs dir, even before the root exists
  mkdir -p "$W/sub/plan/docs"
  printf '# plan\n\n## CURRENT STATE\n\n```\nnextUnit:        A2\nlastCompleted:   A1\nupdatedAt:       2026-09-30T18:00:00Z\n```\n\n| id | status |\n|---|---|\n| A1 | done |\n| A2 | open |\n\n## Change log\n- 2026-09-30T18:00:00Z — A1 done.\n' > "$W/sub/plan/docs/research-ledger.md"
  out="$(cd "$W" && BUILD_MEMORY_ROOT=sub/plan/docs/build bash "$SCRIPTS/check-build-memory.sh" . --planning docs/research-ledger.md 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qF "sub/plan/docs/research-ledger.md"; } || { fail "monorepo: --planning docs/research-ledger.md under a not-yet-created root exit=$rc (want 0)"; printf '%s\n' "$out" | sed 's/^/      /' | head -6; ok=0; }
  [ "$ok" = 1 ] && say "PASS monorepo"
}

# ── BM-TRACE-01: build-trace.py record / stream modes + the validator's trace check ───────────────
# Synthetic Claude Code and Codex transcripts with known totals; env -i so the test session's own harness
# variables never leak into what is measured.
test_trace() {
  local ok=1 W C X D HB S out rc base line kw o
  if ! command -v python3 >/dev/null 2>&1; then say "SKIP trace (no python3)"; return 0; fi
  local TP="$SCRIPTS/build-trace.py"
  W="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$W"; gitify "$W"
  base="$(git -C "$W" rev-parse HEAD)"
  ( cd "$W" && git checkout -q -b demo/t9 && printf 'x\n' > feature.txt && git add feature.txt \
      && git -c user.email=t@t -c user.name=t commit -qm feature ) >/dev/null 2>&1
  # Stand-in harness processes: the script names the harness by the nearest harness process above it, so each
  # case runs under a wrapper named claude / codex / devin (whatever harness runs this test suite is further up).
  HB="$(tmp)/hbin"; mkdir -p "$HB"
  for h in claude codex devin; do
    printf '#!/bin/bash\n[ "$1" = --version ] && { echo "%s 7.7.7"; exit 0; }\n"$@"\n' "$h" > "$HB/$h"; chmod +x "$HB/$h"
  done
  # Every case also carries another harness's leaked variables, which must be ignored.
  local LEAK="CLAUDE_CODE_SESSION_ID=leaked CLAUDE_EFFORT=max CODEX_THREAD_ID=leaked AI_AGENT=claude-code_1-0-0_agent"

  # ── Claude Code: main session (orchestrator, other branch) + worker subagent aW (holds the record call) + its
  # reviewer aR (parentAgentId aW) + an unrelated sibling aX that must not be counted.
  C="$(tmp)"; S="$C/projects/-tmp-demo/sess-1"; mkdir -p "$S/subagents"
  cat > "$C/projects/-tmp-demo/sess-1.jsonl" <<'EOF'
{"type":"assistant","gitBranch":"demo/base","cwd":"/w/demo","timestamp":"2026-11-01T09:00:00Z","message":{"id":"m0","model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_read_input_tokens":100,"cache_creation_input_tokens":0,"output_tokens":5}}}
EOF
  cat > "$S/subagents/agent-aW.jsonl" <<'EOF'
{"type":"assistant","gitBranch":"demo/t9","timestamp":"2026-11-01T10:00:00Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":2,"cache_read_input_tokens":1000,"cache_creation_input_tokens":200,"output_tokens":50,"output_tokens_details":{"thinking_tokens":7}}}}
{"type":"assistant","gitBranch":"demo/t9","timestamp":"2026-11-01T10:00:01Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"text","text":"same message, second block"}],"usage":{"input_tokens":2,"cache_read_input_tokens":1000,"cache_creation_input_tokens":200,"output_tokens":50,"output_tokens_details":{"thinking_tokens":7}}}}
{"type":"system","subtype":"compact_boundary","gitBranch":"demo/t9","timestamp":"2026-11-01T10:05:00Z"}
{"type":"assistant","gitBranch":"demo/t9","timestamp":"2026-11-01T10:10:00Z","message":{"id":"m2","model":"claude-opus-5-5","content":[{"type":"tool_use","name":"Bash","input":{"command":"python3 -I /x/build-memory/scripts/build-trace.py record --ticket T1 --outcome done"}}],"usage":{"input_tokens":3,"cache_read_input_tokens":2000,"cache_creation_input_tokens":300,"output_tokens":60}}}
EOF
  printf '{"agentType":"general-purpose"}\n' > "$S/subagents/agent-aW.meta.json"
  cat > "$S/subagents/agent-aR.jsonl" <<'EOF'
{"type":"assistant","gitBranch":"demo/t9","timestamp":"2026-11-01T10:07:00Z","message":{"id":"m3","model":"claude-haiku-5-5","usage":{"input_tokens":1,"cache_read_input_tokens":0,"cache_creation_input_tokens":500,"output_tokens":20}}}
EOF
  printf '{"parentAgentId":"aW"}\n' > "$S/subagents/agent-aR.meta.json"
  cat > "$S/subagents/agent-aX.jsonl" <<'EOF'
{"type":"assistant","gitBranch":"demo/t9","timestamp":"2026-11-01T10:08:00Z","message":{"id":"m4","model":"claude-opus-5-5","usage":{"input_tokens":9999,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":9999}}}
EOF
  printf '{"parentAgentId":null}\n' > "$S/subagents/agent-aX.meta.json"
  line="$(cd "$W" && env -i PATH="$PATH" HOME="$C" CLAUDE_CONFIG_DIR="$C" CLAUDE_CODE_SESSION_ID=sess-1 CLAUDE_EFFORT=high \
    AI_AGENT=claude-code_9-9-9_agent CODEX_THREAD_ID=leaked "$HB/claude" python3 -I "$TP" record --ticket T1 --outcome done --pr 7 \
    --base-sha "$base" --ci 'ci: pass #7@abc1234 (web 1)' --live n-a --layer engineered \
    --ac met=3,met-engineered=1,partial=0,missed=0 --started 2026-11-01T09:30:00Z --now 2026-11-01T10:30:00Z 2>/dev/null)"; rc=$?
  [ "$rc" -eq 0 ] || { fail "trace: claude record exited $rc"; ok=0; }
  out="$W/docs/build/runs/T1.trace.jsonl"
  [ "$(grep -c . "$out" 2>/dev/null)" = 1 ] || { fail "trace: claude record did not append exactly one line to runs/T1.trace.jsonl"; ok=0; }
  for kw in '"schema":"build-trace/1"' '"recorded_at":"2026-11-01T10:30:00Z"' '"ticket":"T1"' '"attempt":1' '"outcome":"done"' \
            '"branch":"demo/t9"' "\"base\":{\"sha\":\"$base\",\"source\":\"flag\"" '"diff":{"files":1,"insertions":1,"deletions":0}' \
            '"pr":7' '"name":"claude-code","version":"7.7.7","detected_from":"process:claude"' '"model":"claude-opus-5-5"' \
            '"effort":"high","effort_source":"CLAUDE_EFFORT"' '"session":{"id":"sess-1","agent_id":"aW"}' '"wall_s":3600' \
            '"source":"claude-code-transcript","scope":"agent-tree","transcripts":2,"model_calls":3' \
            '"input_tokens":4006,"uncached_input_tokens":6,"cache_read_tokens":3000,"cache_write_tokens":1000' \
            '"output_tokens":130,"reasoning_tokens":7,"peak_context_tokens":2303,"compactions":1' \
            '"claude-haiku-5-5":{"model_calls":1,"input_tokens":501' '"ci_status":"pass"' \
            '"ac":{"met":3,"met_engineered":1,"partial":0,"missed":0}' '"dispatch":"unknown"'; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: claude record lacks $kw"; ok=0; }
  done
  bash "$SCRIPTS/check-build-memory.sh" "$W" >/dev/null 2>&1 || { fail "trace: a valid trace file failed the validator"; ok=0; }

  # ── Codex: root thread th1 (per-response token_usage_record lines, one repeated; its token_count lines must not
  # be used) + child th2 (token_count only, an older rollout) counted; unrelated th3 not. Attempt 2 only appends.
  X="$(tmp)"; mkdir -p "$X/sessions/2026/11/01"
  cat > "$X/sessions/2026/11/01/rollout-2026-11-01T10-00-00-th1.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"th1","cwd":"/w/codex","timestamp":"2026-11-01T10:00:00Z","cli_version":"0.170.0"}}
{"type":"turn_context","payload":{"model":"gpt-x","effort":"xhigh"}}
{"type":"token_usage_record","payload":{"response_id":"r1","usage":{"input_tokens":1000,"cached_input_tokens":800,"cache_write_input_tokens":0,"output_tokens":50,"reasoning_output_tokens":10}}}
{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":99999,"cached_input_tokens":0,"output_tokens":1},"last_token_usage":{"input_tokens":99999}}}}
{"type":"compacted","payload":{}}
{"type":"response_item","payload":{"type":"custom_tool_call","input":"await tools.exec_command({cmd:\"python3 /x/build-trace.py record --ticket T1 --outcome blocked\"})"}}
{"type":"token_usage_record","payload":{"response_id":"r2","usage":{"input_tokens":2000,"cached_input_tokens":1700,"cache_write_input_tokens":0,"output_tokens":70,"reasoning_output_tokens":20}}}
{"type":"token_usage_record","payload":{"response_id":"r2","usage":{"input_tokens":2000,"cached_input_tokens":1700,"cache_write_input_tokens":0,"output_tokens":70,"reasoning_output_tokens":20}}}
EOF
  cat > "$X/sessions/2026/11/01/rollout-2026-11-01T10-05-00-th2.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"th2","parent_thread_id":"th1"}}
{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":20,"reasoning_output_tokens":5},"last_token_usage":{"input_tokens":500}}}}
EOF
  cat > "$X/sessions/2026/11/01/rollout-2026-11-01T10-06-00-th3.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"th3"}}
{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":77777,"cached_input_tokens":0,"output_tokens":7},"last_token_usage":{"input_tokens":77777}}}}
EOF
  local first; first="$(cat "$out")"
  line="$(cd "$W" && env -i PATH="$PATH" HOME="$X" CODEX_HOME="$X" CODEX_THREAD_ID=th1 BUILD_TRACE_DISPATCH=headless \
    BUILD_TRACE_RUN=r1/iter-002 CLAUDE_CODE_SESSION_ID=leaked CLAUDE_EFFORT=max AI_AGENT=claude-code_1-0-0_agent \
    "$HB/codex" python3 -I "$TP" record --ticket T1 --outcome blocked --now 2026-11-01T11:00:00Z 2>/dev/null)"
  [ "$(grep -c . "$out")" = 2 ] || { fail "trace: codex record did not append a second line"; ok=0; }
  [ "$(head -n 1 "$out")" = "$first" ] || { fail "trace: the second record rewrote the first line (byte prefix)"; ok=0; }
  CODEX_EXPECT='"input_tokens":3500,"uncached_input_tokens":900,"cache_read_tokens":2600,"cache_write_tokens":0,"output_tokens":140,"reasoning_tokens":35,"peak_context_tokens":2000,"compactions":1'
  for kw in '"attempt":2' '"outcome":"blocked"' '"name":"codex","version":"7.7.7","detected_from":"process:codex"' '"model":"gpt-x"' \
            '"effort":"xhigh","effort_source":"turn_context"' '"session":{"id":"th1"}' '"dispatch":"headless"' '"dispatch_run":"r1/iter-002"' \
            '"source":"codex-rollout","scope":"thread-tree","threads":2,"model_calls":3' "$CODEX_EXPECT"; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: codex record lacks $kw"; ok=0; }
  done

  # ── Devin: a session store with the lead chain (spawns aW and aX), the worker subagent aW (holds the record call;
  # one response stored twice; one compaction; spawns aR), its reviewer aR, the sibling aX and an orphan chain —
  # the worker's trace counts aW + aR only. A record call on the lead chain counts the whole session.
  D="$(tmp)/sessions.db"
  python3 -I - "$D" <<'PYEOF'
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE sessions (id TEXT PRIMARY KEY, working_directory TEXT NOT NULL, backend_type TEXT NOT NULL, model TEXT NOT NULL,
  agent_mode TEXT NOT NULL, created_at INTEGER NOT NULL, last_activity_at INTEGER NOT NULL, title TEXT, main_chain_id INTEGER,
  metadata TEXT);
CREATE TABLE message_nodes (row_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, node_id INTEGER NOT NULL,
  parent_node_id INTEGER, chat_message TEXT NOT NULL, created_at INTEGER NOT NULL, metadata TEXT, UNIQUE(session_id, node_id));
CREATE TABLE subagent_heads (session_id TEXT NOT NULL, agent_id TEXT NOT NULL, chain_node_id INTEGER NOT NULL,
  updated_at INTEGER NOT NULL, PRIMARY KEY (session_id, agent_id));
""")
c.execute("INSERT INTO sessions VALUES ('dv-1','/w/dv','windsurf','claude-opus-5-5-high','bypass',1793530800,1793534400,NULL,4,NULL)")
def node(nid, par, role, mid=None, model=None, metrics=None, content="", calls=None, summ=None):
    msg = {"message_id": mid or "x%d" % nid, "role": role, "content": content}
    if calls: msg["tool_calls"] = [{"id": "c%d" % nid, "name": "exec", "arguments": {"command": calls}}]
    if metrics: msg["metadata"] = {"metrics": dict(zip(("input_tokens", "cache_read_tokens", "cache_creation_tokens",
                                                       "output_tokens", "context_input_tokens"), metrics)),
                                   "generation_model": model}
    c.execute("INSERT INTO message_nodes (session_id,node_id,parent_node_id,chat_message,created_at,metadata) "
              "VALUES ('dv-1',?,?,?,1793531000,?)", (nid, par, json.dumps(msg),
              json.dumps({"summarized_from": summ}) if summ is not None else None))
node(1, None, "system", content="You are Devin")
node(2, 1, "assistant", "m2", "claude-opus-5-5-high", (10, 100, None, 5, 110))
node(3, 2, "tool", content="Subagent agent_id=aW completed successfully: done")
node(5, 3, "tool", content="Subagent agent_id=aX completed successfully: done")
node(4, 5, "assistant", "m4", content="", calls="python3 -I /x/build-trace.py record --ticket T4 --outcome done")
node(10, None, "system", content="You are a subagent of Devin")
node(11, 10, "assistant", "m11", "claude-opus-5-5-high", (2, 1000, 200, 50, 1202))
node(12, 10, "assistant", "m11", "claude-opus-5-5-high", (2, 1000, 200, 50, 1202))
node(13, 11, "assistant", "m13", "claude-opus-5-5-high", (3, 2000, 300, 60, 2303),
     calls="python3 -I /x/build-trace.py record --ticket T3 --outcome done")
node(14, 13, "tool", content="Subagent agent_id=aR completed successfully: reviewed")
node(15, 14, "assistant", "m15", content="<summary>", summ=13)
node(20, None, "system", content="You are a subagent of Devin")
node(21, 20, "assistant", "m21", "swe-2-high", (1, 0, 500, 20, 501))
node(30, None, "system", content="You are a subagent of Devin")
node(31, 30, "assistant", "m31", "claude-opus-5-5-high", (9999, 0, 0, 9999, 9999))
node(40, None, "system", content="You are a subagent of Devin")
node(41, 40, "assistant", "m41", "claude-opus-5-5-high", (7777, 0, 0, 7777, 7777))
c.executemany("INSERT INTO subagent_heads VALUES ('dv-1',?,?,0)", [("aW", 15), ("aR", 21), ("aX", 31)])
c.commit()
PYEOF
  line="$(cd "$W" && env -i PATH="$PATH" HOME="$X" CHISEL_SESSION_DB="$D" AI_AGENT=devin_3000-12-57_agent $LEAK \
    "$HB/devin" python3 -I "$TP" record --ticket T3 --outcome done --out "$(tmp)/t3.jsonl" 2>/dev/null)"
  local DEVIN_TREE='"input_tokens":4006,"uncached_input_tokens":6,"cache_read_tokens":3000,"cache_write_tokens":1000,"output_tokens":130,"reasoning_tokens":null,"peak_context_tokens":2303,"compactions":1'
  for kw in '"name":"devin-cli","version":"7.7.7","detected_from":"process:devin"' '"model":"claude-opus-5-5-high"' \
            '"effort":"high","effort_source":"model-id"' '"session":{"id":"dv-1","agent_id":"aW"}' \
            '"source":"devin-session-store","scope":"agent-tree","chains":2,"model_calls":3' "$DEVIN_TREE" \
            '"swe-2-high":{"model_calls":1,"input_tokens":501'; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: devin worker record lacks $kw"; ok=0; }
  done
  line="$(cd "$W" && env -i PATH="$PATH" HOME="$X" CHISEL_SESSION_DB="$D" "$HB/devin" python3 -I "$TP" record --ticket T4 \
    --outcome done --out "$(tmp)/t4.jsonl" 2>/dev/null)"
  local DEVIN_ALL='"model_calls":6,"input_tokens":21892,"uncached_input_tokens":17792,"cache_read_tokens":3100,"cache_write_tokens":1000,"output_tokens":17911'
  for kw in '"session":{"id":"dv-1"}' '"scope":"session","chains":5' "$DEVIN_ALL"; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: devin lead-chain record lacks $kw"; ok=0; }
  done

  # ── No session store reachable (e.g. a desktop agent with nothing exposed): harness/model/tier from the run
  # ledger's Harness: line, effort from the model-id suffix, base from its Base: line; usage not-measured.
  printf '# T2 run ledger\n\n- **Harness:** devin-desktop/swe-2-high/subagent · **Base:** `main` @ `%s`\n- **Started:** 2026-11-01T08:00:00Z\n\n## Plan\n' \
    "$(printf '%s' "$base" | cut -c1-8)" > "$W/docs/build/runs/T2.md"
  line="$(cd "$W" && env -i PATH="$PATH" HOME="$X" CHISEL_SESSION_DB="$X/none.db" BUILD_TRACE_WAIT_S=0 python3 -I "$TP" record \
    --harness devin-desktop --ticket T2 --outcome done --dry-run --now 2026-11-01T09:00:00Z 2>/dev/null)"
  for kw in '"label":"devin-desktop/swe-2-high/subagent","name":"devin-desktop"' '"model":"swe-2-high"' \
            '"effort":"high","effort_source":"model-suffix"' '"dispatch":"subagent"' '"source":"run-ledger"' \
            '"wall_s":3600' '"usage":{"source":"not-measured","reason":"devin: no session store at'; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: run-ledger fallback lacks $kw"; ok=0; }
  done
  [ -f "$W/docs/build/runs/T2.trace.jsonl" ] && { fail "trace: --dry-run wrote a file"; ok=0; }
  rm -f "$W/docs/build/runs/T2.md"

  # ── Validator: each malformed line is a trace violation naming the file and BM-TRACE-01.
  local bad
  for bad in 'not json' '{"schema":"build-trace/1","ticket":"T9","outcome":"done","dispatch":"manual","recorded_at":"2026-11-01T00:00:00Z","usage":{}}' \
             '{"schema":"build-trace/1","ticket":"T1","outcome":"merged","dispatch":"manual","recorded_at":"2026-11-01T00:00:00Z","usage":{}}' \
             '{"schema":"build-trace/1","ticket":"T1","outcome":"done","dispatch":"manual","recorded_at":"2026-11-01T00:00:00Z"}'; do
    cp "$out" "$out.keep"; printf '%s\n' "$bad" >> "$out"
    rc=0; o="$(bash "$SCRIPTS/check-build-memory.sh" "$W" 2>&1)" || rc=$?
    { [ "$rc" -eq 1 ] && printf '%s' "$o" | grep -q 'runs/T1.trace.jsonl line 3: .*BM-TRACE-01'; } \
      || { fail "trace: validator did not flag line 3 ($bad) (exit $rc)"; ok=0; }
    mv "$out.keep" "$out"
  done
  bash "$SCRIPTS/check-build-memory.sh" "$W" >/dev/null 2>&1 || { fail "trace: restored trace file failed the validator"; ok=0; }

  # ── Usage errors exit 1; scratch mode without --out exits 2.
  rc=0; python3 -I "$TP" record --ticket 'a b' --outcome done >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || { fail "trace: a malformed ticket id exited $rc (want 1)"; ok=0; }
  local Z; Z="$(tmp)/plain"; mkdir -p "$Z"; git -C "$Z" init -q
  rc=0; ( cd "$Z" && env -i PATH="$PATH" HOME="$Z" AGENT_SCRATCH_DIR="$Z/.s" python3 -I "$TP" record --ticket T1 --outcome done ) >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || { fail "trace: scratch mode without --out exited $rc (want 2)"; ok=0; }

  # ── dispatch-usage: the session a unit's output names is measured from the store; without one, the store is
  # searched by worktree + time window; with no store entry, the output's own usage is used.
  local SJ; SJ="$(tmp)/s.jsonl"
  cat > "$SJ" <<'EOF'
{"type":"system","subtype":"init","session_id":"sess-1","model":"claude-opus-5-5"}
{"type":"result","subtype":"success","is_error":false,"num_turns":12,"duration_ms":61000,"total_cost_usd":1.25,"result":"T1 closed: PR #7","session_id":"sess-1","usage":{"input_tokens":4,"cache_read_input_tokens":900,"cache_creation_input_tokens":100,"output_tokens":70}}
EOF
  dusage() { env -i PATH="$PATH" HOME="$X" CLAUDE_CONFIG_DIR="$C" CODEX_HOME="$X" CHISEL_SESSION_DB="$D" \
               python3 -I "$TP" dispatch-usage --ticket T1 --iter 3 --run r1 --now 2026-11-01T12:00:00Z "$@" 2>/dev/null; }
  line="$(dusage --harness claude --output "$SJ" --cwd /w/demo --since 2026-11-01T08:59:00Z --until 2026-11-01T11:00:00Z --exit-code 0)"
  for kw in '"schema":"build-dispatch/1"' '"ticket":"T1","iter":3,"run":"r1","harness":"claude-code","sessions":["sess-1"],"match":"output"' \
            '"exit_code":0' '"cost_usd":1.25,"num_turns":12' '"source":"claude-code-transcript","scope":"session","transcripts":4,"model_calls":5'; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: dispatch-usage (claude) lacks $kw"; ok=0; }
  done
  line="$(dusage --harness claude-code --cwd /w/demo --since 2026-11-01T08:59:00Z --until 2026-11-01T09:01:00Z)"
  printf '%s' "$line" | grep -qF '"sessions":["sess-1"],"match":"window"' || { fail "trace: dispatch-usage (claude) did not find the session by window"; ok=0; }
  sed 's/sess-1/sess-gone/g' "$SJ" > "$SJ.2"
  line="$(dusage --harness claude --output "$SJ.2" --cwd /nowhere --since 2026-11-01T08:59:00Z --until 2026-11-01T09:01:00Z)"
  printf '%s' "$line" | grep -qF '"source":"claude-code-stream","scope":"process","streams":1,"model_calls":1,"input_tokens":1004' \
    || { fail "trace: dispatch-usage (claude) did not fall back to the stream's usage"; ok=0; }
  [ "$(python3 -I "$TP" result --harness claude --output "$SJ")" = "T1 closed: PR #7" ] || { fail "trace: result (claude) did not print the result text"; ok=0; }
  printf '%s\n' '{"type":"thread.started","thread_id":"th1"}' '{"type":"item.completed","item":{"type":"agent_message","text":"codex done"}}' \
    '{"type":"turn.completed","usage":{"input_tokens":1,"cached_input_tokens":0,"output_tokens":1}}' > "$SJ.codex"
  line="$(dusage --harness codex --output "$SJ.codex" --since 2026-11-01T10:00:00Z --until 2026-11-01T11:00:00Z)"
  for kw in '"harness":"codex","sessions":["th1"],"match":"output"' "$CODEX_EXPECT" '"model":"gpt-x"'; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: dispatch-usage (codex) lacks $kw"; ok=0; }
  done
  line="$(dusage --harness codex --cwd /w/codex --since 2026-11-01T09:59:00Z --until 2026-11-01T10:01:00Z)"
  printf '%s' "$line" | grep -qF '"sessions":["th1"],"match":"window"' || { fail "trace: dispatch-usage (codex) did not find the thread by window"; ok=0; }
  [ "$(python3 -I "$TP" result --harness codex --output "$SJ.codex")" = "codex done" ] || { fail "trace: result (codex) did not print the last agent message"; ok=0; }
  printf '{"schema_version":"ATIF-v1.7","session_id":"dv-1","agent":{"model_name":"Claude Opus 5.5 High"},"steps":[]}\n' > "$SJ.atif"
  line="$(dusage --harness devin --output /dev/null --export "$SJ.atif" --since 2026-11-01T10:00:00Z --until 2026-11-01T11:00:00Z)"
  for kw in '"harness":"devin","sessions":["dv-1"],"match":"export"' '"model":"claude-opus-5-5-high"' "$DEVIN_ALL"; do
    printf '%s' "$line" | grep -qF -- "$kw" || { fail "trace: dispatch-usage (devin) lacks $kw"; ok=0; }
  done
  line="$(dusage --harness devin --cwd /w/dv --since 2026-11-01T10:59:00Z --until 2026-11-01T11:01:00Z)"
  printf '%s' "$line" | grep -qF '"sessions":["dv-1"],"match":"window"' || { fail "trace: dispatch-usage (devin) did not find the session by window"; ok=0; }
  line="$(dusage --harness goose --output /dev/null --since 2026-11-01T10:00:00Z --until 2026-11-01T11:00:00Z)"
  printf '%s' "$line" | grep -qF '"usage":{"source":"not-measured"' || { fail "trace: dispatch-usage (goose) did not read not-measured"; ok=0; }

  # ── Guards marker: a Closed: run ledger created after the marker without a trace file warns (never fails); one
  # created before the marker (v2-clean's T1, here without its trace) does not.
  local G; G="$(tmp)/repo"; cp -R "$HERE/v2-clean" "$G"; gitify "$G"
  printf '<!-- build-memory-guards: 1 -->\n' >> "$G/docs/build/README.md"
  ( cd "$G" && git add -A && git -c user.email=t@t -c user.name=t commit -qm guards ) >/dev/null 2>&1
  o="$(bash "$SCRIPTS/check-build-memory.sh" "$G" 2>&1)"
  printf '%s' "$o" | grep -qF 'trace:' && { fail "trace: a run ledger older than the guards marker drew a trace warning"; ok=0; }
  printf '# T3 — run ledger\n- **Harness:** claude-code/claude-opus-5-5/headless\n- **Closed:** 2026-11-01T10:00:00Z\n\n## Plan\n' > "$G/docs/build/runs/T3.md"
  rc=0; o="$(bash "$SCRIPTS/check-build-memory.sh" "$G" --now 2026-11-02T00:00:00Z 2>&1)" || rc=$?
  printf '%s' "$o" | grep -qF '~ trace: 1 closed run ledger(s) created after the guards marker have no runs/<ID>.trace.jsonl (first: T3.md)' \
    || { fail "trace: a new Closed: run ledger without a trace did not warn"; printf '%s\n' "$o" | grep -i trace | sed 's/^/      /'; ok=0; }
  printf '%s' "$o" | grep -qE '^ *- trace:' && { fail "trace: a missing trace file was a violation (want a warning)"; ok=0; }
  [ "$ok" = 1 ] && say "PASS trace"
}

test_clean
test_violations
test_legacy
test_memory_root
test_adr_index
test_legacy_ledger
test_guards
test_ledger_variants
test_templates
test_seed_from_templates
test_clock_tz
test_truth
test_051
test_new_files
test_planning
test_history
test_reqcov
test_passed_gate_deferrals
test_deferral_ids
test_positional_status
test_monorepo
test_trace

if [ "$FAIL" -eq 0 ]; then
  say "ALL PASS"
  exit 0
fi
say "FAILURES above"
exit 1
