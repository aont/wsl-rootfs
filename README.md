# wsl-rootfs

`wsl-rootfs` is a small Bash utility that converts a container image from a registry into a compressed Linux root filesystem archive (`.tar.xz`) suitable for importing into WSL.

It does this by:
1. Inspecting the image and ensuring there is exactly one `linux/amd64` manifest.
2. Copying the selected manifest by digest into a local OCI layout with `skopeo`.
3. Unpacking the filesystem layers with `umoci`.
4. Creating a rootfs archive with ownership, ACLs, and extended attributes preserved.

## Requirements

The script depends on:

- `bash`
- `skopeo`
- `jq`
- `umoci`
- `tar`
- `xz`

## Usage

```bash
bash ./build.bash <image> <tag> [--digest <sha256:digest>] [--ocipath <path>] [--rootfspath <path>] --output <path/to/rootfs.tar.xz>
```

### Arguments

- `<image>`: Container image name (for example, `ubuntu` or `ghcr.io/org/image`).
- `<tag>`: Container image tag (for example, `latest`, `24.04`).
- `--digest`: Optional full `sha256:` digest of a `linux/amd64` image manifest. The tag remains a required CLI argument.
- `--output`: **Required.** Output archive path.
- `--ocipath`: Optional path to store OCI image data (default: `~/.oci`).
- `--rootfspath`: Optional temporary unpack directory (default: `~/.rootfs`).

### Example

```bash
bash ./build.bash ubuntu 24.04 --output ./dist/ubuntu-24.04-rootfs.tar.xz
```

## Import into WSL

After producing the archive, import it into WSL from PowerShell:

```powershell
wsl --import Ubuntu2404 C:\WSL\Ubuntu2404 .\ubuntu-24.04-rootfs.tar.xz
```

## GitHub Actions workflow (YAML)

You can automate rootfs archive builds on each push using this workflow:

```yaml
name: Build WSL rootfs

on:
  push:
    branches: ["main"]
  workflow_dispatch:

jobs:
  build:
    runs-on: ubuntu-latest

    steps:
      - name: Checkout
        uses: actions/checkout@v4

      - name: Install dependencies
        run: |
          sudo apt-get update
          sudo apt-get install -y skopeo jq umoci tar xz-utils

      - name: Build rootfs archive
        run: |
          chmod +x ./build.bash
          ./build.bash ubuntu 24.04 --output ./dist/ubuntu-24.04-rootfs.tar.xz

      - name: Upload artifact
        uses: actions/upload-artifact@v4
        with:
          name: ubuntu-24.04-rootfs
          path: ./dist/ubuntu-24.04-rootfs.tar.xz
```

This workflow checks out the repository, installs required tools, runs `build.bash`, and uploads the generated rootfs archive as a downloadable workflow artifact.

### Periodic monitoring

The **Monitor Docker images and publish WSL rootfs** workflow checks Docker Hub every six hours, at 00:17, 06:17, 12:17, and 18:17 UTC (03:17, 09:17, 15:17, and 21:17 JST). It builds the first archive for each series and rebuilds when its `linux/amd64` manifest digest changes. The Actions job summary reports the outcome for each series.

Both workflows share repository-wide `vMAJOR.MINOR.PATCH` tags and publish one Release per image build. The first patch release is `v0.0.1`. Each new version starts from the numerically highest matching Git tag or Release tag, including drafts. Components are non-negative integers with no leading zeros, and the tag has no suffix. Monitoring always increments PATCH. Every publication reserves a new tag after a successful build, including forced rebuilds and builds of the same commit. Skipped builds, dry runs, and failed builds leave the version sequence untouched. A publication failure can leave a reserved tag without a published Release.

Monitoring compares the full manifest digest in the latest published Release for that series. New Releases record it in the Release body. Earlier Releases can supply it through their `metadata.json` asset. Monitoring recognizes versioned Releases by their `<id>-amd64.tar.xz` asset and also reads the existing date-and-digest tag format. Manual build assets use a different filename format and do not affect monitoring.

| Monitoring ID | Docker Hub image |
|---|---|
| `alpine-3.25` | `alpine:3.25` |
| `alpine-3.24` | `alpine:3.24` |
| `alpine-edge` | `alpine:edge` |
| `archlinux` | `archlinux:base` |
| `debian-13` | `debian:13` |
| `debian-12` | `debian:12` |
| `ubuntu-26.04` | `ubuntu:26.04` |
| `ubuntu-24.04` | `ubuntu:24.04` |
| `rocky-10` | `rockylinux/rockylinux:10` |
| `rocky-9` | `rockylinux/rockylinux:9` |
| `fedora-45` | `fedora:45` |
| `fedora-44` | `fedora:44` |
| `opensuse-tumbleweed` | `opensuse/tumbleweed:latest` |

### Run manually

In GitHub Actions, select **Monitor Docker images and publish WSL rootfs**, then **Run workflow**. Leave `target` at `all` or enter one monitoring ID. Set `force` to rebuild an unchanged series and `dry_run` to verify the build without publishing. Both default to `false`.

```bash
gh workflow run monitor.yml -f target=rocky-9 -f force=true -f dry_run=true
```

To publish an arbitrary tagged image, run **Build rootfs image and upload to release** with a `docker_hub_image` such as `ubuntu:24.04`. Select a `version_bump` of `patch` (default), `minor`, or `major`. From `v1.2.3`, these produce `v1.2.4`, `v1.3.0`, or `v2.0.0`, respectively. Both workflows use the existing `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` secrets when configured.

```bash
gh workflow run build-image-release.yml -f docker_hub_image=ubuntu:24.04 -f version_bump=patch
```

### Download a rootfs

Find a monitored image by the Release title, such as **v0.0.1 — Rocky Linux 9**, or look for the corresponding archive, such as `rocky-9-amd64.tar.xz`. Earlier monitored Releases are still available under their original tags, such as `rocky-9-20261212-aec7b43ad559`. Each new Release uploads only the rootfs archive. Monitored Releases list the source image, full manifest digest, build time, archive checksum, and build commit in the Release body. [GitHub Releases](https://github.com/aont/wsl-rootfs/releases)

Compare the downloaded archive's checksum with the `Archive SHA-256` value in the Release body, then use the import command provided there.

```bash
sha256sum rocky-9-amd64.tar.xz
```

For a manual build, find the source image in the title, such as **v0.0.2 — ubuntu:24.04**, and download the `<image>_<tag>_<short-commit>.tar.xz` asset. Use its filename in the [WSL import command](#import-into-wsl).

### Add or remove a monitoring target

Edit the array in [images.json](./images.json). Use a unique `id` made of lowercase letters and digits with optional single hyphen or dot separators. Choose a fully qualified image repository and set its `tag` separately. Add `name` to supply a readable Release title, or omit it to use the ID.

1. Confirm that the tag resolves to a single `linux/amd64` image.
2. Run `bash scripts/images.bash all` to validate the configuration, then run `bash tests/build.bash`, `bash tests/monitor.bash`, `bash tests/manual.bash`, and `bash tests/release-tag.bash`.
3. Once the workflow and configuration are on GitHub, run the new ID with `dry_run=true`. For a rollout across all series, use `target=all`, `force=true`, and `dry_run=true`.
4. After the first publication, rerun with `force=false` and check that unchanged series are skipped.

Removing an entry stops future checks for that ID. Its published Releases remain available.

## Notes and limitations

- The script currently selects only `amd64` manifests.
- It fails if zero or multiple `amd64` manifests are found.
- Existing unpacked rootfs data for the selected image under `--rootfspath` is deleted before unpacking.

## License

MIT. See [LICENSE](./LICENSE).
