# Security policy

## Supported versions

Zython is in its 0.x series. Security fixes go into the latest release only.

| Version | Supported |
|---|---|
| 0.1.x | Yes |

## Reporting a vulnerability

Please do **not** open a public issue for a security problem.

Report it privately through GitHub:
[Security → Report a vulnerability](https://github.com/zython-lang/zython/security/advisories/new).
Include the affected version, the platform, and the smallest program or
steps that reproduce the problem.

You will get an acknowledgement within a week. We will keep you informed while
we work on a fix, and credit you in the release notes unless you prefer
otherwise.

## Scope

In scope:

- The `zy` compiler and the runtime it links into every program (memory
  safety, code generated with behaviour different from what the source asks
  for).
- The installers (`install.sh`, `install.ps1`), the build scripts and the way
  `zy` downloads and verifies its compiler backend.
- The in-browser playground on zython-lang.org.

Out of scope: vulnerabilities in a program *written* in Zython that would
exist in the same program run by CPython.
