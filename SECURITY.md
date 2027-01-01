# Security

## Report a problem

Please don't describe a vulnerability in a public issue. Use **Report a vulnerability** on the repository's
[Security tab](https://github.com/morpheuslord/backchatter/security). If the button isn't there, open an issue that
only asks for a private contact.

## What is checked

`security/scan.sh` runs the same scans on your computer as GitHub runs on every push.

| Check | Covers |
|---|---|
| Our own Semgrep rules, `security/semgrep` | Dart and Kotlin: 12 and 10 kinds of mistake |
| Semgrep's published security rules | Python, JavaScript, TypeScript, Kotlin, C, Dockerfiles, Compose |
| CodeQL | Python, JavaScript, TypeScript, C and workflows when they change. Kotlin every Monday |
| Gitleaks | Passwords and keys in every file and the whole history |
| Trivy | Known vulnerabilities in Dart, Python, npm, Java and Kotlin packages, and every Monday in the container images |
| actionlint and zizmor | The GitHub workflows |
| `security/device/test.py` | Started by hand on a machine of your own, never on GitHub. The running app in Android 12 and 15 emulators: encryption, lock, open ports, closed parts |
| `security/guardrails.py` | The app's permissions, open components, backups and cleartext settings |

`security/check-rules.sh` plants a known problem for the Dart, Kotlin, secret, package and guardrail checks on every
run, and fails if one isn't caught.

## What isn't

- CodeQL has no Dart support. Our Dart rules match patterns. They don't follow a value through the program.
- The app runs in emulators, never on a phone. These release checks need a real one: another app can't open the Lab, nothing private
  reaches the log or the database, ending a decryption session really stops it, and uninstalling leaves nothing behind.
- The firmware has never run on a real board, so its radio and USB code is only read and compiled.
- A clean scan doesn't prove that there are no problems.
