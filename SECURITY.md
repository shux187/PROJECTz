# Security Policy

## Supported versions

Only the latest release of Chainlink Log-Triggered Auto-Refund (tags `p115-v*`) receives security fixes.

## Reporting a vulnerability

**Please do not open a public issue for security problems.**

Report it privately. If the repository's **Security** tab offers **Report a vulnerability** (GitHub's private vulnerability reporting, which needs a public repository), use that. Otherwise, contact the maintainer, [shux187](https://github.com/shux187), privately through GitHub. Mention `P115` (`p115-chainlink-auto-refund`) in the report.

Please include:

- what the problem is and where it is (file, function, endpoint or contract);
- steps or a proof of concept to reproduce it;
- the impact you expect;
- any fix you suggest.

## What to expect

- Acknowledgement within 7 days.
- An assessment and a planned fix or mitigation within 30 days for confirmed issues.
- Credit in the release notes and the security advisory, unless you'd rather stay anonymous.

## Scope

This is a portfolio and learning project. It isn't intended for production use without your own review. Automated scanning in CI (the static analysers, property tools and dependency checks in [docs/security-report.md](docs/security-report.md)) is **not** a security audit.
