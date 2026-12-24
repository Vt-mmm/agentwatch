# Release maintenance

Each distributed build gets an immutable version, Git tag, downloadable app/CLI, checksums and a signed Sparkle feed entry. Pushing source alone does not update installed apps.

1. Update `MARKETING_VERSION` and the monotonically increasing `CURRENT_PROJECT_VERSION` in `project.yml`; write `docs/release-VERSION.md`. Run the relevant tests, commit and push `main`.
2. On the signing Mac, run `./scripts/release.sh VERSION prepare`. It builds a universal macOS archive with two build workers, checks the bundled CLI, and signs the ZIP using the existing Sparkle Keychain key. Private keys are never exported. The signature must verify against the public key already embedded in installed apps.
3. Run `./scripts/release.sh VERSION publish`. It rechecks source/artifact hashes, pushes the immutable tag, uploads and verifies draft assets, publishes the release, then signs the feed with the same key, commits and pushes it. The feed never points to an incomplete draft.

Artifacts and build logs are in ignored `Releases/VERSION/`. A failed upload leaves a draft for inspection; do not replace an already published artifact or signing identity. Prepare a new version for changed app contents. A failed feed push can be retried with `git push origin main` after resolving the branch conflict without replacing the release.

From the first version with `SURequireSignedFeed`, installed apps read only a feed signed with the release key (Sparkle 2.9+); earlier versions read the same file and ignore the signature. Never edit `appcast.xml` by hand: any change needs `sign_update appcast.xml` again, which `scripts/release.sh VERSION publish` does.

Members use **Check for Updates…**; automatic checks run hourly while the app is running. Native Keychain signing keeps publication on the signing Mac rather than exporting its private key to CI.

## Windows

A Windows release is two packages plus `release.json` (version, file names, sizes, SHA-256) and `release.json.sig`, its RSA-3072 PKCS#1 SHA-256 signature. The app and `windows/install.ps1` carry the public key. They refuse a manifest that key did not sign, one for another version, a package that differs from the manifest, and a version older than the installed one. The private key stays on the release Mac, never in the repository or in GitHub Actions.

### Once: the release key

On the release Mac:

1. `python3 scripts/windows-release.py keygen` asks for a passphrase, writes the private key to `~/.config/agentwatch-signing/windows-release-key.pem` (or `--key PATH`, or `AGENTWATCH_WINDOWS_KEY`) and puts the public key in `windows/release-public-key.txt` and `windows/install.ps1`.
2. Back up the private key and its passphrase in two separate places. Without them no installed copy accepts another update, and every member reinstalls by hand.
3. Commit the two changed files. A tag build fails while the key is `NOT-SET`.
4. Optional: `security add-generic-password -a agentwatch -s agentwatch-windows-release -w` keeps the passphrase in the login Keychain (it asks for it), so signing does not prompt.

To change the key, ship a release signed with the old key that carries the new public key; sign later releases with the new one.

### Each release

1. Set `<Version>` in `windows/Directory.Build.props`, write `docs/release-windows-VERSION.md`, commit on `main`. Do not push `main` yet.
2. `git tag windows-vVERSION && git push origin windows-vVERSION`. CI tests, builds, records where the packages came from and leaves a draft release.
3. `python3 scripts/windows-release.py prepare VERSION` downloads the draft, checks that this workflow built it from this exact commit, and signs the manifest in `Releases/windows-VERSION/`.
4. `python3 scripts/windows-release.py publish VERSION` uploads the manifest and publishes the release.
5. `git push origin main`. Installed copies and the install command read the new version number there, so this comes last. This matters most for the first signed release: `install.ps1` on `main` installs signed releases only.

There is no downgrade: to take back a release, publish the older code under a higher version.

### What a first install relies on

The one-line command runs `setup.ps1` and `install.ps1` straight from GitHub, so a first install relies on HTTPS and on the `main` branch, as does running that command again. Copies from before signed releases make the same trip once, when they update to the first signed version. After that the app updates with the installer packaged inside it.
