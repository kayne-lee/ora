# Contributing

Thanks for taking a look. Tokamak is a small native app, so the best contributions are focused ones.

## Before you start

- For a bug, open an issue with your macOS version, the affected agent, and the steps to reproduce. Do not paste tokens, `auth.json`, `opencode.db`, or `usage-cache.json`.
- For a new provider or a behavior change, open an issue or a Discussion first so the approach is clear.
- For security issues, follow [SECURITY.md](SECURITY.md) instead of opening a public issue.

## Development

```bash
swift test
./scripts/build-app.sh
```

The test suite uses fixture files in `Tests/TokamakTests/Fixtures/`. Provider tests should not call the network or read the real home directory.

## Adding a provider

1. Add the service to `AccountService` in `Sources/TokamakCore/Accounts/AccountModels.swift`.
2. Add an `AccountUsageProvider` under `Sources/TokamakCore/Accounts/Providers/`.
3. Keep it read-only and read only usage fields, never prompt content.
4. Add fixture-based tests and a live-response test with an injected `HTTPClient` or command runner.
5. Register it in `TokamakApp.swift` and add the display copy.

## Pull requests

- Keep the change to one purpose.
- Include the test command and result in the description.
- Include a screenshot or a short recording for UI changes.
- Do not include personal usage data, credentials, or absolute home paths in fixtures or screenshots.
- By contributing, you agree that your contribution is licensed under the MIT license.
