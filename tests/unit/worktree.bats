#!/usr/bin/env bats
# Tests for `ddev worktree`, run against a fake ddev (see test_helper.bash).

load test_helper

setup() {
    common_setup
    make_source site
}

# ── Creating a clone ─────────────────────────────────────────────────────────

@test "creates a sibling worktree with its own project name" {
    run worktree feat-x
    [ "$status" -eq 0 ]

    [ -d "${PARENT}/site-feat-x" ]
    [ "$(git -C "${PARENT}/site-feat-x" symbolic-ref --short HEAD)" = "feat-x" ]
    grep -qx 'override_config: true' "${PARENT}/site-feat-x/.ddev/config.worktree.local.yaml"
    grep -qx 'name: site-feat-x' "${PARENT}/site-feat-x/.ddev/config.worktree.local.yaml"
    ! grep -q '^additional_hostnames:' "${PARENT}/site-feat-x/.ddev/config.worktree.local.yaml" || false
}

@test "scopes hostnames to each sanitized worktree name" {
    cat >> .ddev/config.yaml <<'EOF'
additional_hostnames: # local aliases
  - api
  - '*.tenant' # wildcard
additional_fqdns:
  - example.org
EOF
    git commit -qam 'aliases'
    cp .ddev/config.yaml "$SANDBOX/original.yaml"
    mv "$SANDBOX/bin/ddev" "$SANDBOX/bin/ddev-fake"
    cat > "$SANDBOX/bin/ddev" <<'EOF'
#!/bin/bash
if [[ "$1" == start ]]; then
    cp .ddev/config.worktree.local.yaml "$DDEV_LOG.at-start"
fi
exec ddev-fake "$@"
EOF
    chmod +x "$SANDBOX/bin/ddev"

    worktree 'Feature/Login_v2' --no-db
    cmp "$DDEV_LOG.at-start" "$PARENT/site-feature-login-v2/.ddev/config.worktree.local.yaml"
    worktree hotfix --no-db --no-start
    for suffix in feature-login-v2 hotfix; do
        config="$PARENT/site-$suffix/.ddev/config.worktree.local.yaml"
        grep -Fxq "name: site-$suffix" "$config"
        grep -Fxq 'additional_hostnames:' "$config"
        grep -Fxq "  - \"api.$suffix\"" "$config"
        grep -Fxq "  - \"*.tenant.$suffix\"" "$config"
        ! grep -Eq 'additional_fqdns|example.org' "$config" || false
    done
    cmp .ddev/config.yaml "$SANDBOX/original.yaml"
}

@test "an empty hostname list adds no override" {
    echo 'additional_hostnames: []' >> .ddev/config.yaml
    git commit -qam 'no aliases'
    worktree empty --no-db --no-start
    config="$PARENT/site-empty/.ddev/config.worktree.local.yaml"
    grep -Fxq 'name: site-empty' "$config"
    ! grep -q '^additional_hostnames:' "$config" || false
}

# Regression: the override must be built from the worktree's own checkout.
# `override_config: true` replaces the hostnames DDEV merged before it, so
# anything read from the source checkout instead ends up on the wrong branch.

@test "a branch's own hostnames are scoped, not the source checkout's" {
    echo 'additional_hostnames: [api]' >> .ddev/config.yaml
    git commit -qam 'api alias'
    git switch -qc feat
    printf 'name: site\nadditional_hostnames: [admin]\n' > .ddev/config.yaml
    git commit -qam 'admin alias'
    git switch -q main

    worktree feat --no-db --no-start
    config="$PARENT/site-feat/.ddev/config.worktree.local.yaml"
    grep -Fxq '  - "admin.feat"' "$config"
    ! grep -Fq 'api.feat' "$config" || false
}

@test "hostnames declared only on the branch are scoped" {
    git switch -qc feat
    echo 'additional_hostnames: [admin]' >> .ddev/config.yaml
    git commit -qam 'admin alias'
    git switch -q main

    worktree feat --no-db --no-start
    grep -Fxq '  - "admin.feat"' "$PARENT/site-feat/.ddev/config.worktree.local.yaml"
}

# Regression: DDEV merges every .ddev/config.*.yaml, not just config.yaml.

@test "hostnames from every committed config file are scoped" {
    echo 'additional_hostnames: [api]' >> .ddev/config.yaml
    echo 'additional_hostnames: [admin]' > .ddev/config.aliases.yaml
    git add -A
    git commit -qm 'aliases in two files'

    worktree feat --no-db --no-start
    config="$PARENT/site-feat/.ddev/config.worktree.local.yaml"
    grep -Fxq '  - "api.feat"' "$config"
    grep -Fxq '  - "admin.feat"' "$config"
}

@test "hostnames declared only in a supplementary config file are scoped" {
    echo 'additional_hostnames: [admin]' > .ddev/config.aliases.yaml
    git add -A
    git commit -qm 'aliases outside config.yaml'

    worktree feat --no-db --no-start
    grep -Fxq '  - "admin.feat"' "$PARENT/site-feat/.ddev/config.worktree.local.yaml"
}

@test "exports the database from the source and imports it into the clone" {
    run worktree feat-x
    [ "$status" -eq 0 ]

    ddev_called '^export-db --gzip --file=.* @site$'
    ddev_called '^start @site-feat-x$'
    ddev_called '^import-db --file=.* @site-feat-x$'
}

@test "removes the database dump afterwards" {
    run worktree feat-x
    [ "$status" -eq 0 ]
    [ -z "$(ls -A "$TMPDIR")" ]
}

@test "--no-db skips export and import" {
    run worktree feat-x --no-db
    [ "$status" -eq 0 ]
    ! ddev_called '^export-db' || false
    ! ddev_called '^import-db' || false
    ddev_called '^start @site-feat-x$'
}

@test "--no-start creates files but does not start DDEV" {
    run worktree feat-x --no-db --no-start
    [ "$status" -eq 0 ]
    [ -d "${PARENT}/site-feat-x" ]
    ! ddev_called '^start' || false
}

@test "checks out an existing local branch" {
    git branch existing
    run worktree existing --no-db --no-start
    [ "$status" -eq 0 ]
    [ "$(git -C "${PARENT}/site-existing" rev-parse HEAD)" = "$(git rev-parse existing)" ]
}

@test "creates a tracking branch for a remote-only branch" {
    git clone -q --bare "$SOURCE" "${SANDBOX}/origin.git"
    git -C "${SANDBOX}/work" clone -q "${SANDBOX}/origin.git" clone-src
    git -C "${SANDBOX}/origin.git" branch remote-only main
    cd "${SANDBOX}/work/clone-src"
    mkdir -p .ddev && echo 'name: site' > .ddev/config.yaml
    git fetch -q origin

    run worktree remote-only --no-db --no-start
    [ "$status" -eq 0 ]
    [ "$(git -C "${SANDBOX}/work/clone-src-remote-only" rev-parse --abbrev-ref '@{upstream}')" = "origin/remote-only" ]
}

@test "copies a gitignored .ddev/ into the clone" {
    echo '.ddev' > .gitignore
    git rm -rq --cached .ddev
    git add .gitignore && git commit -qm "ignore .ddev"

    run worktree feat-x --no-db --no-start
    [ "$status" -eq 0 ]
    grep -qx 'name: site' "${PARENT}/site-feat-x/.ddev/config.yaml"
}

@test "fails outside a DDEV project" {
    cd "${SANDBOX}/work"
    mkdir plain && cd plain
    run worktree feat-x
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not appear to be a DDEV project"* ]] || false
}

@test "requires a branch name" {
    run worktree
    [ "$status" -ne 0 ]
    [[ "$output" == *"Usage:"* ]] || false
}

@test "rejects unknown flags" {
    run worktree feat-x --bogus
    [ "$status" -ne 0 ]
    [[ "$output" == *"Unknown flag: --bogus"* ]] || false
}

# ── Name sanitizing ──────────────────────────────────────────────────────────

@test "lowercases and replaces characters that are invalid in hostnames" {
    run worktree 'feature/Foo_bar' --no-db --no-start
    [ "$status" -eq 0 ]
    [ -d "${PARENT}/site-feature-foo-bar" ]
    grep -qx 'name: site-feature-foo-bar' "${PARENT}/site-feature-foo-bar/.ddev/config.worktree.local.yaml"
    # The git branch keeps its original name.
    [ "$(git -C "${PARENT}/site-feature-foo-bar" symbolic-ref --short HEAD)" = "feature/Foo_bar" ]
}

@test "turns dots into dashes" {
    run worktree 'release/1.2' --no-db --no-start
    [ "$status" -eq 0 ]
    [ -d "${PARENT}/site-release-1-2" ]
}

@test "rejects a name that sanitizes to nothing" {
    run worktree '///' --no-db --no-start
    [ "$status" -ne 0 ]
    [[ "$output" == *"sanitizes to empty string"* ]] || false
}

# ── Collisions and --force ───────────────────────────────────────────────────

@test "refuses an existing target directory without --force" {
    mkdir "${PARENT}/site-feat-x"
    run worktree feat-x --no-db --no-start
    [ "$status" -ne 0 ]
    [[ "$output" == *"Target directory already exists"* ]] || false
}

@test "--force replaces an existing target directory" {
    mkdir "${PARENT}/site-feat-x"
    touch "${PARENT}/site-feat-x/stale"
    run worktree feat-x --force --no-db --no-start
    [ "$status" -eq 0 ]
    [ ! -e "${PARENT}/site-feat-x/stale" ]
    [ -f "${PARENT}/site-feat-x/index.php" ]
}

@test "--force can recreate the same branch's worktree" {
    worktree feat-x --no-db --no-start
    run worktree feat-x --force --no-db --no-start
    [ "$status" -eq 0 ]
    [ "$(git -C "${PARENT}/site-feat-x" symbolic-ref --short HEAD)" = "feat-x" ]
}

@test "--force never replaces another branch's worktree with the same sanitized name" {
    worktree feat-login --no-db --no-start
    echo "work in progress" > "${PARENT}/site-feat-login/wip.txt"

    run worktree feat_login --force --no-db --no-start
    [ "$status" -ne 0 ]
    [[ "$output" == *"is a worktree for branch 'feat-login', not 'feat_login'"* ]] || false
    [ -f "${PARENT}/site-feat-login/wip.txt" ]
}

@test "--force replaces a plain directory whose path is a prefix of a real worktree's" {
    # site-feat-2 is a real worktree; site-feat only shares its path prefix.
    git worktree add -q -b feat-2 "${PARENT}/site-feat-2"
    mkdir "${PARENT}/site-feat"

    run worktree feat --force --no-db --no-start
    [ "$status" -eq 0 ]
    [ "$(git -C "${PARENT}/site-feat" symbolic-ref --short HEAD)" = "feat" ]
    [ -d "${PARENT}/site-feat-2" ]
}

@test "--force from a symlinked project path unregisters the old worktree" {
    worktree feat-x --no-db --no-start
    ln -s "${SANDBOX}/work" "${SANDBOX}/link"
    cd "${SANDBOX}/link/site"

    # A stale registration would make git refuse ("missing but already registered").
    run worktree feat-x --force --no-db --no-start
    [ "$status" -eq 0 ]
    [ "$(git worktree list --porcelain | grep -c '^worktree .*/site-feat-x$')" -eq 1 ]
}

@test "stops before the database export when the branch is checked out elsewhere" {
    git worktree add -q -b feat-x "${PARENT}/somewhere-else"
    run worktree feat-x
    [ "$status" -ne 0 ]
    [[ "$output" == *"already checked out at ${PARENT}/somewhere-else"* ]] || false
    ! ddev_called '^export-db' || false
}

@test "refuses a registered project with the same name" {
    DDEV_REGISTERED="site-feat-x" run worktree feat-x --no-db --no-start
    [ "$status" -ne 0 ]
    [[ "$output" == *"A DDEV project named 'site-feat-x' already exists"* ]] || false
}

@test "a project whose name only starts the same is not a collision" {
    DDEV_REGISTERED="site-feat-x-old" run worktree feat-x --no-db --no-start
    [ "$status" -eq 0 ]
}

# ── Profiles (.ddev/worktree-hooks.yaml) ─────────────────────────────────────

write_hooks() {
    cat > .ddev/worktree-hooks.yaml <<'EOF'
default_profile: full

profiles:
  full:
    copy:
      - .env
      - uploads
    post_create:
      - touch post-create-ran
  minimal:
    copy:
      - .env
EOF
    echo "SECRET=1" > .env
    mkdir -p uploads && echo img > uploads/a.jpg
}

@test "copies profile files and runs post_create in the clone" {
    write_hooks
    run worktree feat-x --no-db
    [ "$status" -eq 0 ]
    [ -f "${PARENT}/site-feat-x/.env" ]
    [ -f "${PARENT}/site-feat-x/uploads/a.jpg" ]
    [ -f "${PARENT}/site-feat-x/post-create-ran" ]
}

@test "--profile selects another profile" {
    write_hooks
    run worktree feat-x --no-db --profile=minimal
    [ "$status" -eq 0 ]
    [ -f "${PARENT}/site-feat-x/.env" ]
    [ ! -e "${PARENT}/site-feat-x/uploads" ]
    [ ! -e "${PARENT}/site-feat-x/post-create-ran" ]
}

@test "an unknown profile fails and lists the available ones" {
    write_hooks
    run worktree feat-x --no-db --profile=nope
    [ "$status" -ne 0 ]
    [[ "$output" == *"  - full"* ]] || false
    [[ "$output" == *"  - minimal"* ]] || false
    [[ "$output" == *"Profile 'nope' not found"* ]] || false
}

# ── omit_project_name_by_default ─────────────────────────────────────────────

@test "with omit_project_name_by_default and no name in config.yaml, no override is written" {
    skip "known bug: the source project name is read only from config.yaml, so the command stops before reaching the omit logic"
    mkdir -p "${HOME}/.ddev"
    echo 'omit_project_name_by_default: true' > "${HOME}/.ddev/global_config.yaml"
    echo 'type: php' > .ddev/config.yaml
    echo 'name: site' > .ddev/config.local.yaml   # the source still needs a name
    git add -A && git commit -qm "omit name"

    run worktree feat-x --no-db --no-start
    [ "$status" -eq 0 ]
    [ ! -e "${PARENT}/site-feat-x/.ddev/config.worktree.local.yaml" ]
}
