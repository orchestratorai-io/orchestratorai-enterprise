# npm audit exceptions

The current lockfile has no accepted exceptions. The former Vertex AI
`gaxios`/`uuid` exception was retired after the dependency chain was updated.

Run `npm run audit:accepted` from the repository root. The gate requires a
complete npm audit v2 report and an exit status consistent with its counts.
Registry errors and invalid reports fail the gate.

Any future exception must identify the package, exact installation paths, package
severity, and every direct advisory by npm advisory source ID, URL, and severity.
Document why it is acceptable and when to remove it. Transitive-only findings
and newly reported advisories require separate review.
