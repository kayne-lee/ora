# Security

Tokamak reads credentials that other CLIs save locally. Please do not open a public issue for a vulnerability.

## Reporting

Use GitHub's private vulnerability reporting:

**https://github.com/kayne-lee/tokamak/security/advisories/new**

Include:

- what you found and why it matters
- the affected version or commit
- steps to reproduce, with secrets removed
- any suggested fix

Never paste an access token, refresh token, `auth.json`, `opencode.db`, or `usage-cache.json` into an issue, discussion, or pull request. Revoke a token you believe was exposed.

## Scope

Useful reports include:

- a provider writing to an agent folder instead of reading it
- prompt or response content being read or logged
- a token appearing in a URL, log, cache, or crash report
- a path traversal or SQLite injection in a local source
- a notification or account setting that does not match what the UI says

## Supported versions

The latest `main` branch and the latest release are supported.
