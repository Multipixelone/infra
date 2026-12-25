function agenix --description "agenix with the nix-secrets rules and identity preselected"
    if test (count $argv) -eq 0
        command agenix --help
        return
    end

    # Prefer the enclosing repository, so nix-secrets worktrees use their own
    # rules. Only its root counts: other repos have unrelated secrets.nix files.
    if not set -q AGENIX_RULES
        for dir in (git rev-parse --show-toplevel 2>/dev/null) $HOME/Documents/Git/nix-secrets
            for name in agenix-rules.nix secrets.nix
                if test -f $dir/$name
                    set -fx AGENIX_RULES $dir/$name
                    break
                end
            end
            set -q AGENIX_RULES; and break
        end
    end

    if contains -- -i $argv; or contains -- --identity $argv
        command agenix $argv
        return
    end

    command agenix --identity $HOME/.ssh/agenix $argv
end
