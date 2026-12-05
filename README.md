# Doxtr reactor builder assets

This image provides assets, the doxtr/reactor needs to build a proper container for generating documentation as downloading these assets takes a long time and they don't change that often. The image is not designed to be used any other way.


# Build podman Image

In order for all of this to work, you need to have podman installed. You can [get it here](https://podman-desktop.io/).

You do not need to do this, but if you want to build the image yourself, you can do so with the following command.

``` bash
$#> podman build -t doxtr/reactor-builder-assets .
```

You can build and push your own version of the image easily with:

```
#> export VERSION=0.0.1 && podman build -t doxtr/reactor-builder-assets:$VERSION . && podman push doxtr/reactor-builder-assets:$VERSION
```

# Building for Github release

Tag what you want to release

``` bash
#> export VERSION=v0.0.19 && git tag $VERSION && git push origin $VERSION
```

Then hit 'Create a new release'on the right side of your github repository.

## Redoing the same version

Delete the tag, tag again, push release button

```
#> export VERSION=v1.0.0
#> git tag -d $VERSION && git push --delete origin $VERSION && git tag $VERSION && git push origin $VERSION
```

# Local Services / Homelab Support

The GitHub Actions workflow (`.github/workflows/build.yml`) and `Dockerfile` support optional local Homelab services configured at runner runtime, with automatic fallback to the internet and DockerHub whenever a service is unreachable.

## Defaults & Configuration Precedence

| Service | Default Host | Override Variables / Inputs |
|---|---|---|
| Local HTTP Proxy | `proxy.ba23.eu` | `local_http_proxy` input, `LOCAL_HTTP_PROXY`, `LOCAL_NO_PROXY` |
| Local APT Mirror / Proxy | `apt.ba23.eu` | `local_apt_mirror` input, `LOCAL_APT_MIRROR`, `LOCAL_APT_PORTS_MIRROR` |
| Local Docker Registry (Harbor) | `registry.ba23.eu` | `local_docker_registry` input, `LOCAL_DOCKER_REGISTRY`, `LOCAL_DOCKER_PROXY_PROJECT`, `LOCAL_DOCKER_REGISTRY_INSECURE`, `LOCAL_DOCKER_REGISTRY_USERNAME`, `LOCAL_DOCKER_REGISTRY_PASSWORD` |

Resolution order (highest priority first):
1. `workflow_dispatch` inputs (`local_http_proxy`, `local_apt_mirror`, `local_docker_registry`)
2. Self-hosted runner OS / `.env` / systemd environment variables (`LOCAL_*`)
3. GitHub Actions repository/organization `vars.*` and `secrets.*`
4. Built-in defaults (`proxy.ba23.eu`, `apt.ba23.eu`, `registry.ba23.eu`)

Set any service variable or input to `none`, `off`, `false`, or `disabled` to explicitly bypass probing and use upstream internet / DockerHub directly.

## Runtime Behavior & Fallback

- **HTTP Proxy**: Probes HTTPS CONNECT and HTTP forwarding on standard ports (`3128`, `8080`, `8888`, `80`, or the configured URL/port). Sets `HTTP_PROXY`/`HTTPS_PROXY` (never persisted as `ENV` in the image) and builds `NO_PROXY` including `localhost`, detected APT/registry hosts, and `LOCAL_NO_PROXY`.
- **APT Mirror / Caching Proxy**: Auto-detects both direct Ubuntu mirrors (`/ubuntu`, `/ubuntu-ports`) and caching proxies such as `apt-cacher-ng` (port `3142`) matching the target Ubuntu suite and architecture (`amd64` / `arm64`). Inside `Dockerfile`, `apt-get update` validates reachability and restores upstream Ubuntu sources automatically on failure or before finishing the layer so no Homelab config leaks into the published image.
- **Harbor / Local Docker Registry**:
  - Supports HTTPS (strict or self-signed TLS), HTTP, and authenticated Harbor instances (`LOCAL_DOCKER_REGISTRY_USERNAME` / `LOCAL_DOCKER_REGISTRY_PASSWORD` or existing `~/.docker/config.json`).
  - When reachable, `build-and-push` and `merge` push and stitch manifests **only** to the local registry (assuming Harbor replication handles upstream DockerHub sync). When unreachable, builds fall back to pushing and merging on DockerHub.
  - Base images (such as `ubuntu:26.04`) are resolved per image/architecture against the local registry (including `LOCAL_DOCKER_PROXY_PROJECT` if configured) and fall back individually to DockerHub if not mirrored locally.
  - Note: For plain HTTP or self-signed HTTPS local registries, the runner's Docker daemon must trust the registry (e.g. `"insecure-registries": ["registry.ba23.eu"]` in `/etc/docker/daemon.json`) for `docker build` / `docker push`; the `merge` job automatically configures Buildx `buildkitd.toml`.

## Local Build Overrides

You can pass build arguments manually when building locally:

```bash
podman build \
  --build-arg BASE_IMAGE=registry.ba23.eu/library/ubuntu:26.04 \
  --build-arg APT_MIRROR=http://apt.ba23.eu/ubuntu \
  --build-arg HTTP_PROXY=http://proxy.ba23.eu:3128 \
  --build-arg HTTPS_PROXY=http://proxy.ba23.eu:3128 \
  -t doxtr/reactor-builder-assets .
```


