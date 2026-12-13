# Updating standalone release binaries

This Go module implements the shared replacement logic for setupmjr, repos and projects.
Each CLI owns its command, version and upstream repository. Call
`selfupdate.Run(tool, repositoryName, currentVersion, args)` with fixed identifiers
and arguments following the subcommand. Only standalone installations are eligible.

Publish one raw asset named `tool_os_arch` (plus `.exe` on Windows) and retain the
versioned archives and distribution channels. The updater resolves the release via
GitHub HTTPS metadata, checks the uploaded asset's SHA-256 and rejects a missing
or ambiguous digest. For immutable releases it also runs `gh release verify-asset`
when GitHub CLI is on PATH. Use a recent authenticated CLI. A failed verification
stops replacement. Without gh the updater warns and relies on the API digest.
Older mutable releases can change at the source.

Run `go test ./...` here as a non-root user. Pin consumers to a reviewed commit
reachable from main. Version tags for the composite actions do not version this
nested module.
