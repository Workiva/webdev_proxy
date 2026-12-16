// Copyright 2019 Workiva Inc.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:io/ansi.dart';
import 'package:io/io.dart';

import 'package:webdev_proxy/src/command_runner.dart';
import 'package:webdev_proxy/src/command_utils.dart';
import 'package:webdev_proxy/src/logging.dart';
import 'package:webdev_proxy/src/port_utils.dart';
import 'package:webdev_proxy/src/webdev_arg_utils.dart';
import 'package:webdev_proxy/src/webdev_proc_utils.dart';
import 'package:webdev_proxy/src/webdev_proxy_server.dart';
import 'package:webdev_proxy/src/webdev_server.dart';

/// The `serve` command for the [WebdevProxy] command-runner.
///
/// Runs `webdev serve` behind a simple HTTP proxy.
class ServeCommand extends Command<int> {
  static const corsFlag = 'cors';
  static const corsOriginOption = 'cors-origin';
  static const rewrite404sFlag = 'rewrite-404s';

  ServeCommand() {
    argParser
      ..addFlag(rewrite404sFlag,
          defaultsTo: true,
          help: 'Rewrite every request that returns a 404 to /index.html')
      ..addFlag(corsFlag,
          defaultsTo: false,
          help: 'Add CORS headers to the responses for requests from '
              'localhost, 127.0.0.1, and [::1] origins (http or https, any '
              'port). Off by default.')
      ..addMultiOption(corsOriginOption,
          valueHelp: 'origin',
          help: 'Also add CORS headers for requests from this exact origin, '
              'such as https://app.example.com. Implies --cors. Repeat or '
              'separate with commas for several origins.');
  }

  @override
  String get description =>
      'Run `webdev serve` (a local web development server) behind a proxy that '
      'supports HTML5 routing by rewriting not-found requests to index.html.';

  @override
  String get invocation =>
      '${super.invocation.replaceFirst(' [arguments]', '')} '
      '[-- [webdev serve arguments]]';

  @override
  String? get usageFooter => _webdevCompatibilityHelp;

  @override
  String get name => 'serve';

  bool get _canUseWebdev => !_missingWebdev && _hasCompatibleWebdev;

  bool get _hasCompatibleWebdev =>
      webdevCompatibility.allows(getGlobalWebdevVersion()!);

  bool get _missingWebdev => getGlobalWebdevVersion() == null;

  @override
  void printUsage() {
    super.printUsage();

    // We want to append the `webdev help serve` output to our own usage output
    // since we allow the passing of `webdev serve` args after the `--`
    // separator. However, we do it here instead of in [usageFooter] so that we
    // can run the process with [ProcessStartMode.inheritStdio], resulting in a
    // better output since it is then able to detect the tty.
    if (_hasCompatibleWebdev) {
      printWebdevServeHelp();
    }
  }

  String? get _webdevCompatibilityHelp {
    if (_missingWebdev) {
      return red.wrap(
        'This command requires that `webdev` be activated globally.\n'
        'Please run the following:\n'
        '\tdart pub global activate webdev "$webdevCompatibility"',
      );
    } else if (!_hasCompatibleWebdev) {
      return red.wrap(
        'This command is only compatible with `webdev $webdevCompatibility`, '
        'but you currently have webdev ${getGlobalWebdevVersion()} active.\n'
        'Please run the following to activate a compatible version:\n'
        '\tdart pub global activate webdev "$webdevCompatibility"',
      );
    }
    return null;
  }

  @override
  Future<int> run() async {
    if (!_canUseWebdev) {
      print(_webdevCompatibilityHelp);
      return ExitCode.usage.code;
    }

    // This command doesn't allow specifying any arguments at the webdev_proxy
    // level. Instead arguments should be passed to the `webdev` process by
    // passing them after the `--` separator.
    //
    // To enforce this, we validate that [argResults.rest] is exactly equal to
    // all the arguments after the `--`.
    assertNoPositionalArgsBeforeSeparator(name, argResults!, usageException);
    final corsOrigins = parseCorsOrigins(argResults!, usageException);

    final exitCodeCompleter = Completer<int>();
    var interruptReceived = false;
    final proxies = <WebdevProxyServer>[];
    var proxiesFailed = false;
    StreamSubscription? sigintSub;
    StreamSubscription? sigtermSub;
    WebdevServer? webdevServer;

    void shutDown(int code) async {
      await Future.wait([
        if (sigintSub != null) sigintSub.cancel(),
        if (sigtermSub != null) sigtermSub.cancel(),
        if (webdevServer != null) webdevServer.close(),
        ...proxies.map((proxy) => proxy.close()),
      ]);
      if (!exitCodeCompleter.isCompleted) {
        exitCodeCompleter.complete(code);
      }
    }

    // Shutdown everything and exit on user interrupt.
    sigintSub = ProcessSignal.sigint.watch().listen((_) {
      interruptReceived = true;
      log.info('Interrupt received, exiting.\n');
      shutDown(ExitCode.success.code);
    });
    if (!Platform.isWindows) {
      sigtermSub = ProcessSignal.sigterm.watch().listen((_) {
        interruptReceived = true;
        log.info('Termination signal received, exiting.\n');
        shutDown(ExitCode.success.code);
      });
    }

    // Parse the hostname to serve each dir on (defaults to localhost).
    final hostnameResults = parseHostname(argResults!.rest);
    final hostname = hostnameResults.hostname;
    final remainingArgs = hostnameResults.remainingArgs;

    // Parse the directory:port mappings that will be used by the proxy servers.
    // Each proxy will be mapped to a `webdev serve` instance on another port.
    final portsToServeByDir = parseDirectoryArgs(argResults!.rest);

    // Find open ports for each of the directories to be served by webdev.
    final portsToProxyByDir = {
      for (final dir in portsToServeByDir.keys) dir: await findUnusedPort()
    };

    final startupTimer = Stopwatch()..start();

    // Start the underlying `webdev serve` process.
    webdevServer = await WebdevServer.start([
      if (hostname != 'localhost') '--hostname=$hostname',
      ...remainingArgs,
      for (final dir in portsToServeByDir.keys)
        '$dir:${portsToProxyByDir[dir]}',
    ]);

    // Forward webdev stdout bytes directly so the terminal interprets ANSI
    // escape sequences and \r-based line rewrites natively.
    webdevServer.stdoutBytes.listen((bytes) => stdout.add(bytes));

    // Stop proxies and exit if webdev exits.
    unawaited(webdevServer.exitCode.then((code) {
      if (!interruptReceived && !proxiesFailed) {
        log.info('Terminating proxy because webdev serve exited.\n');
        shutDown(code);
      }
    }));

    // Start a proxy server for each directory.
    for (final dir in portsToServeByDir.keys) {
      try {
        proxies.add(await WebdevProxyServer.start(
          dir: dir,
          hostname: hostname,
          portToProxy: portsToProxyByDir[dir],
          portToServe: portsToServeByDir[dir]!,
          rewrite404s: argResults![rewrite404sFlag] == true,
          cors: argResults![corsFlag] == true,
          corsOrigins: corsOrigins,
        ));
      } catch (e, stackTrace) {
        proxiesFailed = true;
        log.severe(
            'Failed to start proxy server on port ${portsToServeByDir[dir]}',
            e,
            stackTrace);
        shutDown(ExitCode.unavailable.code);
        break;
      }
    }

    if (!proxiesFailed) {
      // Wait for build_runner to report completion via webdev's stdout.
      // build_runner emits one of these lines when the initial build
      // finishes, regardless of whether -v/verbose is set (e.g.
      // 'Built with build_runner' or 'Built with build_runner/aot').
      final buildCompletePattern = RegExp(
        r'(Built|Failed to build) with build_runner',
      );
      await Future.any([
        webdevServer.stdoutLines.firstWhere(
          (line) => buildCompletePattern.hasMatch(line),
        ),
        exitCodeCompleter.future,
      ]);

      if (!exitCodeCompleter.isCompleted) {
        final elapsedSeconds =
            (startupTimer.elapsedMilliseconds / 1000).toStringAsFixed(1);
        stdout.writeln('[INFO] Succeeded after $elapsedSeconds seconds');
      }
    }

    startupTimer.stop();

    return exitCodeCompleter.future;
  }
}

/// Returns the `--cors-origin` values, or calls [usageException] if one isn't
/// an exact origin or if `--no-cors` is also given.
List<String> parseCorsOrigins(
    ArgResults argResults, void Function(String message) usageException) {
  final origins = argResults[ServeCommand.corsOriginOption] as List<String>;
  if (origins.isNotEmpty &&
      argResults.wasParsed(ServeCommand.corsFlag) &&
      argResults[ServeCommand.corsFlag] == false) {
    usageException('--no-${ServeCommand.corsFlag} can\'t be combined with '
        '--${ServeCommand.corsOriginOption}.');
  }
  for (final origin in origins) {
    final problem = _corsOriginProblem(origin);
    if (problem != null) {
      usageException(
          'Invalid --${ServeCommand.corsOriginOption} "$origin": $problem');
    }
  }
  return origins;
}

final _hostPattern = RegExp(r'^[a-z0-9.-]+$');

/// Returns why [value] isn't an origin in the form a browser sends in the
/// `Origin` header, or null if it is one.
String? _corsOriginProblem(String value) {
  const expected = 'expected an origin such as https://app.example.com';
  final Uri uri;
  try {
    uri = Uri.parse(value);
  } on FormatException {
    return expected;
  }
  if (!uri.isScheme('http') && !uri.isScheme('https')) {
    return '$expected (http or https)';
  }
  if (uri.host.contains('*')) {
    return 'wildcards aren\'t supported; list each origin';
  }
  final isIpv6 = uri.host.contains(':');
  if (uri.host.isEmpty || (!isIpv6 && !_hostPattern.hasMatch(uri.host))) {
    return expected;
  }
  if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
    return 'the port must be between 1 and 65535';
  }
  if (uri.origin != value) {
    return 'use the exact origin, ${uri.origin}';
  }
  return null;
}
