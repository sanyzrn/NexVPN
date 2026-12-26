# Releasing NexVPN

Use one label on a same-repository PR targeting main before merging.

| Label | Build channel | GitHub release |
| --- | --- | --- |
| Neither | CI only | None |
| release | stable | Latest |
| release-beta | beta | Prerelease |
| Both | Rejected | None |

The merged PR workflow runs Go checks, version and manifest tests, builds the
Windows installer and Android APK and runs Flutter analysis and tests.
Each clean checkout applies the same patch and build increment. Both channels
use numeric tags such as v0.2.3, so a later stable release also increments
both numbers. The updater continues to distinguish prereleases via GitHub.

Review the merged revision before approving the existing android-signing
environment. Keep required reviewers enabled there. Keys stay in the signing
job, which verifies the APK certificate and version and the signed manifest.
Only the downstream job has write permission. It requires main to still match
the tested merge, pushes the version commit and tag atomically without force,
then uploads all four assets to a draft before publishing with generated notes.
If repository rules block the push, publication stops. No protections are
modified. If upload fails after tagging, inspect the tag and signed artifact
before completing the draft. Existing versions are never overwritten.

Running the draft workflow manually on main retains the existing preview
behavior. It does not increment the version or publish. For a local dry run
use `python -m unittest discover -s scripts` with Python 3.11+ and OpenSSL 3.
The tests use disposable fixtures and an ephemeral key. The regular build
workflow also builds an unsigned Windows installer and a development-signed
Android package without accessing release secrets.
