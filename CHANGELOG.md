## Unreleased

- Behavior change: `serve` now answers 403 to requests whose `Host` header
  names a host other than `localhost`, the `--hostname` value, or an IP
  address, with any `webdev` version. This is the check that `webdev` 5 makes
  against DNS rebinding. If you open the app through another host name, pass
  it after `--`, for example `webdev_proxy serve -- --hostname=myapp.test`.
- Remove the `/$sseHandler` proxy. It served webdev's live-reload channel for
  webdev versions older than 2.5.9 (dwds < 4.0.0), which require a Dart SDK
  older than 3.0 and so cannot run with this package. Newer webdev versions
  serve that channel as `$dwdsSseHandler` on webdev serve's own port, so the
  browser connects to it directly.
- While `webdev serve` refuses connections, for example while it starts,
  `serve` answers each request with 503 and logs one warning. Before, each
  request got a 500 and logged a stack trace.
- Add the repeatable `--cors-origin` option to `serve`, which also allows CORS
  requests from the given exact origins. The proxy drops the `Origin` header of
  those requests before it forwards them, since the build daemon behind
  `webdev serve` rejects non-loopback origins.
- Forward the client's `Host` header to `webdev serve` instead of the address
  of the `webdev serve` port. dwds builds the URL of its dev handler from that
  header, so the injected client now opens its live-reload connection,
  `$dwdsSseHandler`, through the proxy rather than directly to the
  `webdev serve` port. The proxy doesn't buffer
  `text/event-stream` responses, so that connection gets each event as
  `webdev` sends it. With `webdev` 5, which rejects a `Host` that isn't
  `localhost`, its `--hostname`, or an IP address, a proxy opened through
  another name (such as an `/etc/hosts` alias) now gets `webdev`'s 403. Pass
  that name to `webdev`: `webdev_proxy serve -- --hostname=<name>`.

## 0.1.16

- Allow `webdev` versions up to `<6.0.0` (support `webdev` 5.x).
- Parse the `webdev` version from the last line of `webdev --version` output, so
  that the first `serve` after a Dart SDK change does not fail with a
  `FormatException`.
- Add the opt-in `--cors` flag to `serve`, so that a page on another loopback
  origin can load the app.

## 0.1.15

- Allow `webdev` versions up to `<5.0.0` (support `webdev` 4.x).
- Match `Built with build_runner/aot` output in addition to `Built with build_runner`.

## 0.1.14

- #67 Detect build readiness from webdev stdout for compatibility with Dart 3 / newer webdev versions.

## 0.1.13

- #50 Bump Workiva/gha-dart-oss from 0.1.5 to 0.1.7 in the gha group across 1 directory

- #51 Raise the meta dependency min to v1.16.0

- #52 raise_min_dart_sdk_2_19

## 0.1.12

- Update ranges of dependencies so that in Dart 3 we can resolve to analyzer 6, while still working with Dart 2.19. https://github.com/Workiva/webdev_proxy/pull/46

## 0.1.11

- Update webdev installation message to use `dart pub global activate` rather
than `pub global activate`.

## 0.1.10

- Use Dart 2.19.6 in CI

## 0.1.9

- Updated to null safety. Dart SDK minimum of 2.12.

## 0.1.8

- Dependency upgrades https://github.com/Workiva/webdev_proxy/pull/26

## 0.1.7

- #24 Use dart pub instead of just pub

## 0.1.6

- Dependency upgrades #20

## 0.1.5

- #19 Replace deprecated commands with new dart commands

## 0.1.4

- #17 Fix wildcard to include branch names with slashes

## 0.1.3

- Dependency upgrades

## 0.1.2

- Update the minimum Dart SDK version to 2.11.0

## 0.1.1

- Fix bug when using `--hostname` that would cause the build daemon to fail to
start.

## 0.1.0

- Initial release!
