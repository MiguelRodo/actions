"""Render the Debian publication ledger using the Python standard library."""

from html import escape


def render(records):
    """Render every observation in insertion order, newest first."""
    lines = [
        "# Historical Debian packages",
        "",
        "Generated from [archive.json](archive.json). Newest observations appear first.",
        "A verified observation matches an APT publication to the upstream asset by SHA-256.",
        "Release-only files have no known APT publication. Missing, conflicting and",
        "unverified observations are gaps. Later entries can supersede earlier evidence.",
        "Assets may change or disappear. Always verify downloaded bytes against the",
        "recorded digest and check the package metadata before installing.",
        "",
        "| File | Bytes | SHA-256 | Status | APT evidence |",
        "| --- | ---: | --- | --- | --- |",
    ]
    for record in reversed(records):
        def cell(key):
            return escape(str(record[key] or "—")).replace("|", "&#124;").replace("\n", " ")

        name = cell("filename")
        url = record["asset_url"]
        if url and url.startswith("https://github.com/") and not any(
            char.isspace() or char in "()[]<>|\\" for char in url + name
        ):
            name = f"[{name}]({url})"
        lines.append(
            f"| {name} | {cell('size')} | <code>{cell('sha256')}</code> | "
            f"{cell('status')} | {cell('apt_evidence')} |"
        )
    return "\n".join(lines) + "\n"
