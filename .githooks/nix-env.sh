# Sourced by the git hooks. Runs build commands inside the Nix dev shell
# (which provides libssh + pkg-config) unless we're already in one or nix
# isn't installed. Without this, `zig build` in a hook fails to find libssh.
in_devshell() {
    if [ -z "${IN_NIX_SHELL:-}" ] && command -v nix >/dev/null 2>&1 && [ -f flake.nix ]; then
        nix develop --quiet -c "$@"
    else
        "$@"
    fi
}
