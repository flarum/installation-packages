# Flarum Installation Packages

Ready-to-unpack archives of Flarum, for hosts without SSH access or Composer (most shared hosting). Each archive holds Flarum, its bundled extensions and the extension manager, with every dependency already installed for one PHP version.

If you can use the command line, [install Flarum with Composer](https://docs.flarum.org/install) instead.

## Download

Download the archives from the [releases](https://github.com/flarum/installation-packages/releases). Each release holds the latest Flarum version of a major line, with an archive for every supported PHP version:

| Archive | Use it when |
|---|---|
| `flarum-<version>-php<X.Y>` | you can point your web root at Flarum's `public` directory |
| `flarum-<version>-no-public-dir-php<X.Y>` | you cannot change the web root (the files of `public` are at the top level, and the rest of the install is blocked from the web) |

Pick the archive for the PHP version your host runs. `SHA256SUMS` in each release lists the checksums.

## Usage

1. Unpack the archive into your web root.
2. Open the site in your browser.
3. Follow the installer.

See [Installing by unpacking an archive](https://docs.flarum.org/install#installing-by-unpacking-an-archive) for details.

## How the archives are built

The [build workflow](.github/workflows/build.yml) runs when Flarum publishes a release, from the refresh workflow, or by hand. For each PHP version and layout it:

1. builds the archive on that PHP version ([`bin/build.sh`](bin/build.sh)): the skeleton released with the Flarum version, `flarum/core` pinned to that version, and the newest compatible dependencies;
2. fails if `composer audit` reports a security advisory for any locked package, other than those the skeleton or `versions.json` ignores;
3. unpacks the archive, loads the web installer, installs Flarum with every bundled extension, and loads the forum and its API ([`bin/smoke-test.sh`](bin/smoke-test.sh)).

When every archive passes, they are published as the assets of the release for that version ([`bin/publish-release.sh`](bin/publish-release.sh)), and the download table in the Flarum docs is updated ([`bin/update-docs-table.sh`](bin/update-docs-table.sh)).

### Keeping the archives current

An archive is a snapshot: its dependencies do not change after it is built. The [refresh workflow](.github/workflows/refresh.yml) runs daily ([`bin/refresh-plan.sh`](bin/refresh-plan.sh)). For the latest release of each major line it builds the archives again when:

- there is no release for it here yet (a new Flarum release);
- its archives are 7 days old;
- `composer audit` reports an advisory for the `composer.lock` of any archive (each release carries them in `composer-locks.tar.gz`), with the same exceptions.

A rebuild replaces the assets of the release, so the download links stay the same.

The PHP versions for each major line are in [`versions.json`](versions.json).

Its `ignore_advisories` lists advisories with no fixed release for that major line, which would otherwise stop every build. They are ignored only while building and auditing the archives. The `composer.json` in the archives does not ignore them, so Composer refuses to install or update extensions on the forum until its admin decides to add the entry themselves. For Flarum 1, see [the advisory for Flarum itself](https://docs.flarum.org/1.x/update#the-advisory-for-flarum-itself).

To build and test without publishing, run the build workflow with **Publish** turned off. To build one archive locally on the PHP you have installed:

```sh
FLARUM_VERSION=v2.1.0 BUNDLE_NAME=no-public-dir OUTPUT_DIR=dist bin/build.sh
```
