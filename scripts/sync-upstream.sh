#!/usr/bin/env bash
# Sync your customized fork with the upstream mirzabot source,
# and optionally mirror upstream GitHub Releases onto your fork
# using your customized branch (default: draft — not vanilla upstream).
#
# Customizations live ONLY on draft. Releases/tags are created ONLY from draft.
# After merging upstream into draft, scripts/custom-watchlist.txt is checked:
# if a watched customization was dropped (or forbidden text came back), you get
# an alert with search keys to re-add / fix it.
#
# Code sync only (default — never publishes releases):
#   ./scripts/sync-upstream.sh
#   ./scripts/sync-upstream.sh --push
#   ./scripts/sync-upstream.sh --check-watch   # compare last merge parents if any,
#                                             # else only verify keep-markers on draft
#
# Sync code + create any missing releases on your fork:
#   ./scripts/sync-upstream.sh --release
#   ./scripts/sync-upstream.sh --release --latest-only
#   ./scripts/sync-upstream.sh --release-only
#
# One custom version (latest upstream source + draft changes):
#   ./scripts/sync-upstream.sh --custom-release
#   ./scripts/sync-upstream.sh --custom-release 0.5.6.1-custom.1
#
# Env overrides:
#   UPSTREAM_REMOTE=upstream  ORIGIN_REMOTE=origin
#   CUSTOM_BRANCH=draft       MAIN_BRANCH=main
#   UPSTREAM_REPO=mahdiMGF2/mirzabot
#   WATCHLIST_FILE=scripts/custom-watchlist.txt

set -euo pipefail

UPSTREAM_REMOTE="${UPSTREAM_REMOTE:-upstream}"
ORIGIN_REMOTE="${ORIGIN_REMOTE:-origin}"
CUSTOM_BRANCH="${CUSTOM_BRANCH:-draft}"
MAIN_BRANCH="${MAIN_BRANCH:-main}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-main}"
UPSTREAM_REPO="${UPSTREAM_REPO:-mahdiMGF2/mirzabot}"
UPSTREAM_TAG_REFS="refs/upstream-tags/${UPSTREAM_REMOTE}"
WATCHLIST_FILE="${WATCHLIST_FILE:-scripts/custom-watchlist.txt}"

DO_PUSH=0
DRY_RUN=0
PREPARE_RELEASE=0
SKIP_MAIN=0
DO_RELEASE=0
RELEASE_ONLY=0
LATEST_ONLY=0
RETARGET=0
CUSTOM_RELEASE=0
CUSTOM_VERSION=""
CHECK_WATCH_ONLY=0
SKIP_WATCH=0

RED=$'\033[31m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
CYAN=$'\033[36m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

info()  { printf '%s[INFO]%s %s\n' "$CYAN" "$RESET" "$*"; }
ok()    { printf '%s[OK]%s %s\n' "$GREEN" "$RESET" "$*"; }
warn()  { printf '%s[WARN]%s %s\n' "$YELLOW" "$RESET" "$*"; }
err()   { printf '%s[ERROR]%s %s\n' "$RED" "$RESET" "$*" >&2; }
die()   { err "$*"; exit 1; }

usage() {
    cat <<'EOF'
Sync customized fork with upstream, optionally mirroring releases.

Code sync (default — never publishes releases):
  ./scripts/sync-upstream.sh
  ./scripts/sync-upstream.sh --push
  ./scripts/sync-upstream.sh --dry-run

Release sync (creates missing GitHub releases on YOUR fork):
  ./scripts/sync-upstream.sh --release
  ./scripts/sync-upstream.sh --release --latest-only
  ./scripts/sync-upstream.sh --release-only

Custom version (one release; tree = latest upstream source + draft changes):
  ./scripts/sync-upstream.sh --custom-release
  ./scripts/sync-upstream.sh --custom-release 0.5.6.1-custom.1

Notes:
  - Keep fork changes committed on draft before syncing
  - Releases/tags always target draft (or --branch), never plain upstream
  - Watchlist runs AFTER merge: alerts only if a watched item was lost
    or forbidden text came back (not merely because upstream lacks it)

How release sync works:
  - Reads releases from the upstream GitHub repo
  - For each release missing on your fork, creates the same tag/title
  - GitHub tag is created at your draft HEAD (includes customizations)
  - Notes = upstream notes + custom-changes section
  - Existing fork releases are left alone (unless --retarget)

How --custom-release works:
  - Merges latest upstream source into draft first (unless --release-only)
  - Publishes one fork release whose tree is that merge
  - Tag defaults to <version file>-custom.N (or the version you pass)
  - Notes list the draft-only changes versus upstream/main
  - Does not copy historical upstream tags

Options:
  -b, --branch NAME       Custom branch (default: draft)
  -m, --main NAME         Local main mirror branch (default: main)
      --upstream-branch   Upstream branch (default: main)
      --upstream-repo     Upstream GitHub repo (default: mahdiMGF2/mirzabot)
      --watch-file PATH   Customization watchlist (default: scripts/custom-watchlist.txt)
      --check-watch       Run post-merge-style watchlist check only (no sync)
      --skip-watch        Skip watchlist check after merge
      --skip-main         Do not update local main
      --push              Push main + custom branch to origin after code sync
      --release           After code sync, mirror missing upstream releases
      --release-only      Only mirror releases (skip code merge)
      --latest-only       With --release: only sync the newest upstream release
      --custom-release [VER]  Publish one custom version from latest upstream
                          source merged with draft changes. VER optional;
                          default is <upstream version>-custom.N
      --retarget          Recreate existing fork releases onto current custom HEAD
      --prepare-release   Write RELEASE_NOTES_DRAFT.md (no publish)
      --dry-run           Show actions without changing git/GitHub
  -h, --help              Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -b|--branch) CUSTOM_BRANCH="${2:?}"; shift 2 ;;
        -m|--main) MAIN_BRANCH="${2:?}"; shift 2 ;;
        --upstream-branch) UPSTREAM_BRANCH="${2:?}"; shift 2 ;;
        --upstream-repo) UPSTREAM_REPO="${2:?}"; shift 2 ;;
        --watch-file) WATCHLIST_FILE="${2:?}"; shift 2 ;;
        --check-watch) CHECK_WATCH_ONLY=1; shift ;;
        --skip-watch) SKIP_WATCH=1; shift ;;
        --skip-main) SKIP_MAIN=1; shift ;;
        --push) DO_PUSH=1; shift ;;
        --release) DO_RELEASE=1; shift ;;
        --release-only) DO_RELEASE=1; RELEASE_ONLY=1; shift ;;
        --latest-only) LATEST_ONLY=1; shift ;;
        --custom-release)
            CUSTOM_RELEASE=1
            shift
            if [[ $# -gt 0 && "$1" != -* ]]; then
                CUSTOM_VERSION="$1"
                shift
            fi
            ;;
        --retarget) RETARGET=1; shift ;;
        --prepare-release) PREPARE_RELEASE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown option: $1 (use --help)" ;;
    esac
done

# Release sync needs the custom branch on origin so --target resolves.
if [[ "$DO_RELEASE" -eq 1 || "$CUSTOM_RELEASE" -eq 1 ]]; then
    DO_PUSH=1
fi

run() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '%s[DRY-RUN]%s %s\n' "$YELLOW" "$RESET" "$*"
        return 0
    fi
    "$@"
}

require_clean_worktree() {
    if [[ -n "$(git status --porcelain)" ]]; then
        die "Working tree is dirty. Commit or stash your changes first."
    fi
}

remote_exists() {
    git remote get-url "$1" >/dev/null 2>&1
}

branch_exists_local() {
    git show-ref --verify --quiet "refs/heads/$1"
}

tree_contains() {
    local treeish="$1" needle="$2"
    git grep -Fq -- "$needle" "$treeish" -- lang admin.php index.php keyboard.php table.php payment 2>/dev/null
}

diff_mentions() {
    local from_ref="$1" to_ref="$2" needle="$3"
    git diff -U0 "$from_ref" "$to_ref" -- lang admin.php index.php keyboard.php table.php payment 2>/dev/null | grep -Fq -- "$needle"
}

print_search_hints() {
    local primary="$1"
    local hints_csv="${2:-}"
    local hint
    printf '  search: %s\n' "$primary"
    printf '  tip:    rg -n %q admin.php index.php keyboard.php table.php payment/ lang/\n' "$primary"
    if [[ -n "$hints_csv" && "$hints_csv" != "$primary" ]]; then
        IFS=',' read -r -a hint_arr <<<"$hints_csv"
        for hint in "${hint_arr[@]}"; do
            hint="$(printf '%s' "$hint" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
            [[ -n "$hint" && "$hint" != "$primary" ]] || continue
            printf '  also:   rg -n %q admin.php index.php keyboard.php table.php payment/ lang/\n' "$hint"
        done
    fi
}

# Compare draft BEFORE merge vs AFTER merge.
# Alert only when a watched customization was lost, or forbidden text returned.
check_watchlist_after_merge() {
    local before_ref="$1"
    local after_ref="${2:-HEAD}"
    local alerts=0
    local kind key hints phrase note rest
    local before_has after_has

    [[ "$SKIP_WATCH" -eq 1 ]] && return 0

    if [[ ! -f "$WATCHLIST_FILE" ]]; then
        warn "No watchlist at ${WATCHLIST_FILE} (skipping)"
        return 0
    fi

    echo
    info "Post-merge watchlist check (${WATCHLIST_FILE})"
    info "before=${before_ref:0:12}  after=${after_ref:0:12}"

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -n "$line" ]] || continue

        kind="${line%%|*}"
        rest="${line#*|}"

        case "$kind" in
            # Restored feature / edit that must survive the merge
            keep)
                phrase="${rest%%|*}"
                note="${rest#*|}"
                [[ "$phrase" != "$note" ]] || note=""

                before_has=0
                after_has=0
                tree_contains "$before_ref" "$phrase" && before_has=1
                tree_contains "$after_ref" "$phrase" && after_has=1

                if [[ "$before_has" -eq 1 && "$after_has" -eq 0 ]]; then
                    alerts=$((alerts + 1))
                    printf '\n%s[ALERT]%s Watched customization was REMOVED by the merge — re-add it\n' "$RED" "$RESET"
                    printf '  marker: %s%s%s\n' "$BOLD" "$phrase" "$RESET"
                    [[ -n "$note" ]] && printf '  note:   %s\n' "$note"
                    print_search_hints "$phrase" ""
                    printf '  action: search, restore from before-merge commit %s if needed\n' "${before_ref:0:12}"
                    printf '  restore: git checkout %s -- PATH\n' "$before_ref"
                elif [[ "$before_has" -eq 0 ]]; then
                    warn "keep-marker not on draft before merge (add it first): ${phrase}"
                fi
                ;;
            # Whole file that must still exist after merge
            file)
                phrase="${rest%%|*}"
                note="${rest#*|}"
                [[ "$phrase" != "$note" ]] || note=""

                before_has=0
                after_has=0
                git cat-file -e "${before_ref}:${phrase}" 2>/dev/null && before_has=1
                git cat-file -e "${after_ref}:${phrase}" 2>/dev/null && after_has=1

                if [[ "$before_has" -eq 1 && "$after_has" -eq 0 ]]; then
                    alerts=$((alerts + 1))
                    printf '\n%s[ALERT]%s Watched file was DELETED by the merge — restore it\n' "$RED" "$RESET"
                    printf '  file:   %s%s%s\n' "$BOLD" "$phrase" "$RESET"
                    [[ -n "$note" ]] && printf '  note:   %s\n' "$note"
                    printf '  restore: git checkout %s -- %s\n' "$before_ref" "$phrase"
                elif [[ "$before_has" -eq 0 ]]; then
                    warn "watched file missing before merge: ${phrase}"
                fi
                ;;
            # Text you deleted on draft — alert only if merge brought it back
            phrase)
                phrase="${rest%%|*}"
                note="${rest#*|}"
                [[ "$phrase" != "$note" ]] || note=""

                before_has=0
                after_has=0
                tree_contains "$before_ref" "$phrase" && before_has=1
                tree_contains "$after_ref" "$phrase" && after_has=1

                if [[ "$before_has" -eq 0 && "$after_has" -eq 1 ]]; then
                    alerts=$((alerts + 1))
                    printf '\n%s[ALERT]%s Forbidden text CAME BACK after merge — remove it again\n' "$RED" "$RESET"
                    printf '  phrase: %s%s%s\n' "$BOLD" "$phrase" "$RESET"
                    [[ -n "$note" ]] && printf '  note:   %s\n' "$note"
                    print_search_hints "$phrase" ""
                fi
                ;;
            # Lang key you customized — alert if merge changed that key on draft
            lang_key)
                key="${rest%%|*}"
                hints="${rest#*|}"
                [[ "$key" != "$hints" ]] || hints="$key"

                if diff_mentions "$before_ref" "$after_ref" "$key"; then
                    alerts=$((alerts + 1))
                    printf '\n%s[ALERT]%s Watched lang key changed during merge — re-check your edit\n' "$YELLOW" "$RESET"
                    printf '  key:    %s%s%s\n' "$BOLD" "$key" "$RESET"
                    print_search_hints "$key" "$hints"
                    printf '  diff:   git diff %s %s -- lang | rg -n %q\n' \
                        "${before_ref:0:12}" "${after_ref:0:12}" "$key"
                fi
                ;;
            *)
                warn "Unknown watchlist kind '${kind}' in: ${line}"
                ;;
        esac
    done <"$WATCHLIST_FILE"

    echo
    if [[ "$alerts" -eq 0 ]]; then
        ok "Watchlist OK — merge did not drop watched customizations."
    else
        warn "Watchlist: ${alerts} item(s) need attention. Re-add/fix using the search tips above."
    fi
    return 0
}

# Standalone check: verify keep-markers currently exist on draft (no upstream noise).
check_watchlist_on_draft() {
    local draft_ref="${1:-$CUSTOM_BRANCH}"
    local alerts=0 kind phrase note rest
    local use_worktree=0

    [[ "$SKIP_WATCH" -eq 1 ]] && return 0
    [[ -f "$WATCHLIST_FILE" ]] || { warn "No ${WATCHLIST_FILE}"; return 0; }

    if [[ -n "$(git status --porcelain -- lang admin.php index.php keyboard.php table.php payment)" ]]; then
        use_worktree=1
        info "Also counting uncommitted worktree edits for keep/file checks"
    fi

    echo
    info "Draft watchlist sanity check (markers must exist on ${draft_ref})"

    marker_present() {
        local needle="$1"
        if tree_contains "$draft_ref" "$needle"; then
            return 0
        fi
        if [[ "$use_worktree" -eq 1 ]] && git grep -Fq -- "$needle" -- lang admin.php index.php keyboard.php table.php payment 2>/dev/null; then
            return 0
        fi
        return 1
    }

    file_present() {
        local path="$1"
        if git cat-file -e "${draft_ref}:${path}" 2>/dev/null; then
            return 0
        fi
        if [[ "$use_worktree" -eq 1 && -f "$path" ]]; then
            return 0
        fi
        return 1
    }

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -n "$line" ]] || continue
        kind="${line%%|*}"
        rest="${line#*|}"

        if [[ "$kind" == "keep" ]]; then
            phrase="${rest%%|*}"
            note="${rest#*|}"
            [[ "$phrase" != "$note" ]] || note=""
            if ! marker_present "$phrase"; then
                alerts=$((alerts + 1))
                printf '\n%s[ALERT]%s keep-marker missing on draft — re-add this customization\n' "$RED" "$RESET"
                printf '  marker: %s%s%s\n' "$BOLD" "$phrase" "$RESET"
                [[ -n "$note" ]] && printf '  note:   %s\n' "$note"
                print_search_hints "$phrase" ""
            fi
        elif [[ "$kind" == "file" ]]; then
            phrase="${rest%%|*}"
            note="${rest#*|}"
            [[ "$phrase" != "$note" ]] || note=""
            if ! file_present "$phrase"; then
                alerts=$((alerts + 1))
                printf '\n%s[ALERT]%s watched file missing on draft — restore it\n' "$RED" "$RESET"
                printf '  file:   %s%s%s\n' "$BOLD" "$phrase" "$RESET"
                [[ -n "$note" ]] && printf '  note:   %s\n' "$note"
            fi
        fi
    done <"$WATCHLIST_FILE"

    # Forbidden phrases currently on draft
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -n "$line" ]] || continue
        kind="${line%%|*}"
        [[ "$kind" == "phrase" ]] || continue
        rest="${line#*|}"
        phrase="${rest%%|*}"
        note="${rest#*|}"
        [[ "$phrase" != "$note" ]] || note=""
        if tree_contains "$draft_ref" "$phrase"; then
            alerts=$((alerts + 1))
            printf '\n%s[ALERT]%s Forbidden phrase present on draft — remove it\n' "$YELLOW" "$RESET"
            printf '  phrase: %s%s%s\n' "$BOLD" "$phrase" "$RESET"
            [[ -n "$note" ]] && printf '  note:   %s\n' "$note"
            print_search_hints "$phrase" ""
        fi
    done <"$WATCHLIST_FILE"

    echo
    if [[ "$alerts" -eq 0 ]]; then
        ok "Draft still has all keep-markers (and no forbidden phrases)."
    else
        warn "Draft watchlist: ${alerts} issue(s). Fix before relying on sync."
    fi
}

require_gh() {
    command -v gh >/dev/null 2>&1 || die "'gh' CLI is required for --release. Install: https://cli.github.com/"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        gh auth status >/dev/null 2>&1 || die "'gh' is not authenticated. Run: gh auth login"
    fi
}

json_query() {
    if command -v jq >/dev/null 2>&1; then
        jq "$@"
    else
        die "'jq' is required for --release. Install jq."
    fi
}

origin_repo_slug() {
    local url slug
    url="$(git remote get-url "$ORIGIN_REMOTE")"
    slug="$(printf '%s' "$url" | sed -E 's#(git@github\.com:|https://github\.com/)##; s#\.git$##')"
    [[ -n "$slug" ]] || die "Could not parse GitHub repo from remote '${ORIGIN_REMOTE}' (${url})"
    printf '%s' "$slug"
}

latest_upstream_tag() {
    local ref
    ref="$(git for-each-ref --merged "${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}" \
        --sort=-version:refname --count=1 --format='%(refname)' "${UPSTREAM_TAG_REFS}/" 2>/dev/null || true)"
    if [[ -z "$ref" ]]; then
        ref="$(git for-each-ref --sort=-version:refname --count=1 \
            --format='%(refname)' "${UPSTREAM_TAG_REFS}/")"
    fi
    printf '%s' "${ref#"${UPSTREAM_TAG_REFS}/"}"
}

custom_changes_block() {
    local base_ref="${UPSTREAM_TAG_REFS}/$1"
    local log=""
    if git show-ref --verify --quiet "$base_ref"; then
        log="$(git log --oneline "${base_ref}..${CUSTOM_BRANCH}" 2>/dev/null | head -n 40 || true)"
    else
        log="$(git log --oneline "${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}..${CUSTOM_BRANCH}" 2>/dev/null | head -n 40 || true)"
    fi
    if [[ -z "$log" ]]; then
        printf '(no extra commits listed — tree still includes whatever is on %s)\n' "$CUSTOM_BRANCH"
    else
        printf '%s\n' "$log"
    fi
}

build_release_notes() {
    local tag="$1"
    local upstream_body="$2"
    local custom_sha="$3"
    local origin_slug="$4"

    cat <<EOF
## Customized fork release

This release matches upstream tag \`${tag}\`, published from branch \`${CUSTOM_BRANCH}\` (\`${custom_sha}\`) **including local customizations**.

- Upstream release: https://github.com/${UPSTREAM_REPO}/releases/tag/${tag}
- Fork commit: https://github.com/${origin_slug}/commit/${custom_sha}

### Custom commits (on \`${CUSTOM_BRANCH}\`)
\`\`\`
$(custom_changes_block "$tag")
\`\`\`

---

### Upstream release notes

${upstream_body:-_(no upstream release body)_}
EOF
}

list_upstream_release_tags() {
    local limit=100
    [[ "$LATEST_ONLY" -eq 1 ]] && limit=1
    gh release list -R "$UPSTREAM_REPO" --limit "$limit" --json tagName,createdAt \
        | json_query -r 'sort_by(.createdAt) | reverse | .[].tagName'
}

fork_has_release() {
    local tag="$1" origin_slug="$2"
    gh release view "$tag" -R "$origin_slug" >/dev/null 2>&1
}

delete_fork_release_and_tag() {
    local tag="$1" origin_slug="$2"
    if fork_has_release "$tag" "$origin_slug"; then
        warn "Deleting existing fork release ${tag}..."
        run gh release delete "$tag" -R "$origin_slug" --yes --cleanup-tag
    else
        if [[ "$DRY_RUN" -eq 1 ]]; then
            info "Would delete remote tag ${tag} if present"
        else
            git push "$ORIGIN_REMOTE" ":refs/tags/${tag}" 2>/dev/null || true
        fi
    fi
}

create_or_sync_release() {
    local tag="$1"
    local origin_slug="$2"
    local custom_sha="$3"
    local upstream_body name is_prerelease notes_file
    local create_args=()

    info "── Release ${tag} ──"

    if fork_has_release "$tag" "$origin_slug"; then
        if [[ "$RETARGET" -eq 0 ]]; then
            ok "Already on fork: ${tag}"
            return 0
        fi
        delete_fork_release_and_tag "$tag" "$origin_slug"
    fi

    upstream_body="$(gh release view "$tag" -R "$UPSTREAM_REPO" --json body -q .body 2>/dev/null || true)"
    name="$(gh release view "$tag" -R "$UPSTREAM_REPO" --json name -q .name 2>/dev/null || printf '%s' "$tag")"
    is_prerelease="$(gh release view "$tag" -R "$UPSTREAM_REPO" --json isPrerelease -q .isPrerelease 2>/dev/null || echo false)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        info "Would create GitHub release ${tag} on ${origin_slug}"
        info "  title=${name} target=${custom_sha:0:7} (${CUSTOM_BRANCH}) prerelease=${is_prerelease}"
        return 0
    fi

    notes_file="$(mktemp)"
    build_release_notes "$tag" "$upstream_body" "$custom_sha" "$origin_slug" >"$notes_file"

    create_args=(
        release create "$tag"
        -R "$origin_slug"
        --title "$name"
        --notes-file "$notes_file"
        --target "$custom_sha"
    )
    if [[ "$is_prerelease" == "true" ]]; then
        create_args+=(--prerelease)
    fi

    gh "${create_args[@]}"
    rm -f "$notes_file"
    ok "Published fork release ${tag} → ${custom_sha:0:7} (customized)"
}

upstream_version_string() {
    local ver
    ver="$(git show "${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}:version" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ -z "$ver" ]]; then
        ver="$(latest_upstream_tag)"
    fi
    printf '%s' "$ver"
}

validate_custom_tag() {
    local tag="$1"
    [[ -n "$tag" ]] || die "Custom release version is empty."
    [[ "$tag" != *" "* && "$tag" != *".." && "$tag" != -* && "$tag" != */* ]] \
        || die "Invalid custom release version: ${tag}"
}

# Next free <upstream-version>-custom.N, or the version passed by the user.
resolve_custom_tag() {
    local origin_slug="$1"
    local base n candidate
    if [[ -n "$CUSTOM_VERSION" ]]; then
        validate_custom_tag "$CUSTOM_VERSION"
        printf '%s' "$CUSTOM_VERSION"
        return 0
    fi

    base="$(upstream_version_string)"
    [[ -n "$base" ]] || die "Could not read a version from upstream source (version file or tag)."
    n=1
    while true; do
        candidate="${base}-custom.${n}"
        if fork_has_release "$candidate" "$origin_slug"; then
            n=$((n + 1))
            continue
        fi
        if [[ "$DRY_RUN" -eq 0 ]] && git ls-remote --tags "$ORIGIN_REMOTE" "refs/tags/${candidate}" | grep -q .; then
            n=$((n + 1))
            continue
        fi
        printf '%s' "$candidate"
        return 0
    done
}

draft_changes_summary() {
    local upstream_ref="$1"
    local stat log
    stat="$(git diff --stat "${upstream_ref}..${CUSTOM_BRANCH}" 2>/dev/null | head -n 80 || true)"
    log="$(git log --oneline --no-merges "${upstream_ref}..${CUSTOM_BRANCH}" 2>/dev/null | head -n 40 || true)"
    if [[ -z "$stat" && -z "$log" ]]; then
        printf '(draft has no extra changes versus %s)\n' "$upstream_ref"
        return 0
    fi
    if [[ -n "$log" ]]; then
        printf 'Commits:\n%s\n' "$log"
    fi
    if [[ -n "$stat" ]]; then
        printf '\nDiff stat:\n%s\n' "$stat"
    fi
}

build_custom_release_notes() {
    local tag="$1"
    local upstream_sha="$2"
    local upstream_ver="$3"
    local custom_sha="$4"
    local origin_slug="$5"
    local upstream_ref="${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}"

    cat <<EOF
## Custom release \`${tag}\`

This package is the latest source of \`${UPSTREAM_REPO}\` (\`${upstream_ver}\`, \`${upstream_sha}\`) with the changed items from \`${CUSTOM_BRANCH}\` merged in.

- Upstream tree: https://github.com/${UPSTREAM_REPO}/commit/${upstream_sha}
- Fork commit: https://github.com/${origin_slug}/commit/${custom_sha}
- Custom branch: \`${CUSTOM_BRANCH}\`

### Draft changes versus \`${upstream_ref}\`
\`\`\`
$(draft_changes_summary "$upstream_ref")
\`\`\`
EOF
}

publish_custom_release() {
    local origin_slug custom_sha upstream_sha upstream_ref upstream_ver tag notes_file
    local create_args=()

    require_gh
    origin_slug="$(origin_repo_slug)"
    upstream_ref="${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}"
    custom_sha="$(git rev-parse "${CUSTOM_BRANCH}")"
    upstream_sha="$(git rev-parse "$upstream_ref")"
    upstream_ver="$(upstream_version_string)"

    echo
    info "Custom release: latest ${upstream_ref} @ ${upstream_sha:0:7} (version ${upstream_ver:-unknown})"
    info "Plus draft changes on ${CUSTOM_BRANCH} @ ${custom_sha:0:7}"

    if ! git merge-base --is-ancestor "$upstream_ref" "${CUSTOM_BRANCH}"; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            warn "Draft does not contain ${upstream_ref} yet. A real run merges it before publishing."
        else
            die "${CUSTOM_BRANCH} does not contain ${upstream_ref}. Sync code first so the release matches latest upstream source."
        fi
    fi

    tag="$(resolve_custom_tag "$origin_slug")"
    info "Custom version: ${tag}"

    if fork_has_release "$tag" "$origin_slug"; then
        if [[ "$RETARGET" -eq 0 ]]; then
            die "Fork already has release ${tag}. Pass a new version, or --retarget to recreate it on current ${CUSTOM_BRANCH}."
        fi
        delete_fork_release_and_tag "$tag" "$origin_slug"
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        info "Would create GitHub release ${tag} on ${origin_slug}"
        info "  target=${custom_sha:0:7} (${CUSTOM_BRANCH}) base=${upstream_sha:0:7} (${upstream_ver})"
        info "  tree = latest upstream source + merged draft changes"
        return 0
    fi

    notes_file="$(mktemp)"
    build_custom_release_notes "$tag" "$upstream_sha" "$upstream_ver" "$custom_sha" "$origin_slug" >"$notes_file"

    create_args=(
        release create "$tag"
        -R "$origin_slug"
        --title "$tag"
        --notes-file "$notes_file"
        --target "$custom_sha"
        --latest
    )
    gh "${create_args[@]}"
    rm -f "$notes_file"
    ok "Published custom release ${tag} → ${custom_sha:0:7} (latest upstream source + draft changes)"
}

sync_releases() {
    local origin_slug custom_sha tag count=0 created=0 skipped=0

    require_gh
    command -v jq >/dev/null 2>&1 || die "'jq' is required for --release."

    origin_slug="$(origin_repo_slug)"
    custom_sha="$(git rev-parse "${CUSTOM_BRANCH}")"

    echo
    info "Release sync: upstream=${UPSTREAM_REPO} → fork=${origin_slug}"
    info "New releases target ${CUSTOM_BRANCH} @ ${custom_sha:0:7} (includes your customizations)"
    if [[ "$LATEST_ONLY" -eq 1 ]]; then
        info "Mode: latest upstream release only"
    else
        info "Mode: all upstream releases (create any missing on fork)"
    fi
    echo

    while IFS= read -r tag; do
        [[ -n "$tag" ]] || continue
        count=$((count + 1))

        if fork_has_release "$tag" "$origin_slug" && [[ "$RETARGET" -eq 0 ]]; then
            ok "Already on fork: ${tag}"
            skipped=$((skipped + 1))
            continue
        fi

        create_or_sync_release "$tag" "$origin_slug" "$custom_sha"
        if [[ "$DRY_RUN" -eq 1 ]] || fork_has_release "$tag" "$origin_slug"; then
            created=$((created + 1))
        fi
    done < <(list_upstream_release_tags)

    echo
    ok "Release sync done. checked=${count} created/updated=${created} skipped_existing=${skipped}"
    warn "Backfilled releases all point at current ${CUSTOM_BRANCH} HEAD so packages include your customizations (not a rebuild of each historical upstream tree)."
}

prepare_release_notes() {
    local tag="$1"
    local outfile="RELEASE_NOTES_DRAFT.md"
    local based_on="${tag:-unknown}"
    local date_str
    date_str="$(date -u +%Y-%m-%d)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        info "Would write ${outfile}"
        return 0
    fi

    cat >"$outfile" <<EOF
# Release draft (${date_str})

Based on upstream: \`${based_on}\`
Custom branch: \`${CUSTOM_BRANCH}\` @ \`$(git rev-parse --short HEAD)\`

## Changes vs upstream
\`\`\`
$(git log --oneline "${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}..HEAD" 2>/dev/null | head -n 50 || echo "(none)")
\`\`\`
EOF
    ok "Wrote ${outfile} (not published)"
}

sync_code() {
    local UPSTREAM_REF COMMITS_TO_MERGE merge_status pre_merge_sha

    UPSTREAM_REF="${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}"
    git rev-parse --verify "$UPSTREAM_REF" >/dev/null 2>&1 \
        || die "Missing ${UPSTREAM_REF} after fetch."

    info "Current HEAD vs ${UPSTREAM_REF}: behind=$(git rev-list --count "HEAD..${UPSTREAM_REF}" 2>/dev/null || echo 0), ahead=$(git rev-list --count "${UPSTREAM_REF}..HEAD" 2>/dev/null || echo 0)"

    if [[ "$SKIP_MAIN" -eq 0 ]]; then
        if ! branch_exists_local "$MAIN_BRANCH"; then
            info "Creating local ${MAIN_BRANCH} from ${UPSTREAM_REF}"
            run git branch "$MAIN_BRANCH" "$UPSTREAM_REF"
        fi

        info "Updating ${MAIN_BRANCH} to match ${UPSTREAM_REF}..."
        run git checkout "$MAIN_BRANCH"
        if [[ "$DRY_RUN" -eq 0 ]]; then
            if git merge-base --is-ancestor "$MAIN_BRANCH" "$UPSTREAM_REF"; then
                git merge --ff-only "$UPSTREAM_REF"
                ok "${MAIN_BRANCH} fast-forwarded to ${UPSTREAM_REF}"
            elif git merge-base --is-ancestor "$UPSTREAM_REF" "$MAIN_BRANCH"; then
                warn "${MAIN_BRANCH} is ahead of upstream; leaving it as-is."
            else
                warn "${MAIN_BRANCH} diverged — resetting to ${UPSTREAM_REF} (custom work belongs on ${CUSTOM_BRANCH})."
                git reset --hard "$UPSTREAM_REF"
                ok "${MAIN_BRANCH} reset to ${UPSTREAM_REF}"
            fi
        else
            info "Would checkout ${MAIN_BRANCH} and fast-forward/reset to ${UPSTREAM_REF}"
        fi
    fi

    if ! branch_exists_local "$CUSTOM_BRANCH"; then
        info "Creating custom branch ${CUSTOM_BRANCH} from ${MAIN_BRANCH}"
        run git checkout -b "$CUSTOM_BRANCH" "$MAIN_BRANCH"
    else
        run git checkout "$CUSTOM_BRANCH"
    fi

    pre_merge_sha="$(git rev-parse HEAD)"
    COMMITS_TO_MERGE="$(git rev-list --count "HEAD..${UPSTREAM_REF}" 2>/dev/null || echo 0)"
    if [[ "$COMMITS_TO_MERGE" -eq 0 ]]; then
        ok "Custom branch '${CUSTOM_BRANCH}' already contains ${UPSTREAM_REF}."
        info "No merge performed — skipping post-merge watchlist (use --check-watch for draft sanity)."
    else
        info "Merging ${UPSTREAM_REF} into ${CUSTOM_BRANCH} (${COMMITS_TO_MERGE} commit(s))..."
        if [[ "$DRY_RUN" -eq 1 ]]; then
            info "Would run: git merge --no-edit ${UPSTREAM_REF}"
            info "Would then check watchlist: before=${pre_merge_sha:0:12} after=HEAD"
        else
            set +e
            git merge --no-edit "$UPSTREAM_REF"
            merge_status=$?
            set -e
            if [[ "$merge_status" -ne 0 ]]; then
                err "Merge conflict while syncing upstream into '${CUSTOM_BRANCH}'."
                echo
                warn "Resolve conflicts (keep your draft customizations where needed), then:"
                echo "  git add -A && git commit"
                echo "  ./scripts/sync-upstream.sh --check-watch"
                echo "  ./scripts/sync-upstream.sh --push"
                echo
                warn "To abort: git merge --abort"
                exit 1
            fi
            ok "Merged ${UPSTREAM_REF} into ${CUSTOM_BRANCH}"
            check_watchlist_after_merge "$pre_merge_sha" "HEAD"
        fi
    fi
}

# ── Main ─────────────────────────────────────────────────────

cd "$(git rev-parse --show-toplevel)"

[[ "$DRY_RUN" -eq 1 ]] && warn "Dry-run mode: no git/GitHub changes will be made."

remote_exists "$UPSTREAM_REMOTE" || die "Remote '${UPSTREAM_REMOTE}' not found. Add it with:
  git remote add upstream git@github.com:mahdiMGF2/mirzabot.git"

remote_exists "$ORIGIN_REMOTE" || die "Remote '${ORIGIN_REMOTE}' not found."

if [[ "$DRY_RUN" -eq 0 && "$CHECK_WATCH_ONLY" -eq 0 ]]; then
    require_clean_worktree
fi

START_BRANCH="$(git branch --show-current)"
info "Starting on branch: ${START_BRANCH}"

# Upstream and fork releases can use the same tag name for different commits.
info "Fetching ${UPSTREAM_REMOTE} (branches + upstream tag refs)..."
run git -c "remote.${UPSTREAM_REMOTE}.fetch=+refs/tags/*:${UPSTREAM_TAG_REFS}/*" \
    fetch "$UPSTREAM_REMOTE" --no-tags --prune --no-prune-tags

UPSTREAM_REF="${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}"

if [[ "$CHECK_WATCH_ONLY" -eq 1 ]]; then
    run git checkout "$CUSTOM_BRANCH" 2>/dev/null || true
    # If HEAD is a merge commit, compare first parent (pre-merge draft) → HEAD
    if git rev-parse -q --verify "HEAD^2" >/dev/null 2>&1; then
        info "Latest commit looks like a merge — checking what the merge changed vs watchlist"
        check_watchlist_after_merge "HEAD^1" "HEAD"
    else
        check_watchlist_on_draft "$CUSTOM_BRANCH"
    fi
    ok "Watchlist check finished."
    exit 0
fi

if [[ "$RELEASE_ONLY" -eq 0 ]]; then
    sync_code
else
    info "Release-only mode: skipping code merge"
    run git checkout "$CUSTOM_BRANCH"
fi

LATEST_TAG="$(latest_upstream_tag)"
info "Latest upstream tag: ${BOLD}${LATEST_TAG:-'(none)'}${RESET}"

if [[ "$PREPARE_RELEASE" -eq 1 ]]; then
    prepare_release_notes "$LATEST_TAG"
fi

if [[ "$DO_PUSH" -eq 1 ]]; then
    info "Pushing to ${ORIGIN_REMOTE}..."
    if [[ "$SKIP_MAIN" -eq 0 && "$RELEASE_ONLY" -eq 0 ]]; then
        run git push "$ORIGIN_REMOTE" "$MAIN_BRANCH"
    fi
    run git push "$ORIGIN_REMOTE" "$CUSTOM_BRANCH"
    ok "Pushed to ${ORIGIN_REMOTE}"
elif [[ "$DO_RELEASE" -eq 0 ]]; then
    info "Not pushing (pass --push to update ${ORIGIN_REMOTE})."
fi

if [[ "$DO_RELEASE" -eq 1 ]]; then
    sync_releases
fi

if [[ "$CUSTOM_RELEASE" -eq 1 ]]; then
    publish_custom_release
fi

if [[ "$DO_RELEASE" -eq 0 && "$CUSTOM_RELEASE" -eq 0 ]]; then
    echo
    info "No releases published. To mirror upstream releases onto your customized fork:"
    echo "  ./scripts/sync-upstream.sh --release"
    echo "  ./scripts/sync-upstream.sh --release --latest-only"
    echo "Or publish one custom version from latest upstream source + draft changes:"
    echo "  ./scripts/sync-upstream.sh --custom-release"
fi

if [[ "$DRY_RUN" -eq 0 ]]; then
    git checkout "$CUSTOM_BRANCH" >/dev/null 2>&1 || true
fi

echo
if [[ "$DO_RELEASE" -eq 1 && "$CUSTOM_RELEASE" -eq 1 ]]; then
    ok "Finished on '${CUSTOM_BRANCH}' (code + release sync + custom version)."
elif [[ "$CUSTOM_RELEASE" -eq 1 ]]; then
    ok "Finished on '${CUSTOM_BRANCH}' (code sync + custom version)."
elif [[ "$DO_RELEASE" -eq 1 ]]; then
    ok "Finished on '${CUSTOM_BRANCH}' (code + release sync)."
else
    ok "Finished on '${CUSTOM_BRANCH}' (code sync only — no releases)."
fi
