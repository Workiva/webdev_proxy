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

@TestOn('vm')
import 'package:pub_semver/pub_semver.dart';
import 'package:test/test.dart';

import 'package:webdev_proxy/src/webdev_proc_utils.dart';

import 'util.dart';

void main() {
  group('getGlobalWebdevVersion()', () {
    setUp(() {
      cachedWebdevVersionResult = null;
    });

    tearDown(() {
      cachedWebdevVersionResult = null;
    });

    test('with webdev not activated', () async {
      await deactivateWebdev();
      expect(getGlobalWebdevVersion(), isNull);
    });

    test('with webdev activated', () async {
      await activateWebdev(webdevCompatibility.toString());
      final version = getGlobalWebdevVersion();
      expect(version, isNotNull);
      expect(webdevCompatibility.allows(version!), isTrue);
    });
  });

  group('parseWebdevVersionOutput()', () {
    test('parses plain version output', () {
      expect(parseWebdevVersionOutput('4.0.3\n'), Version(4, 0, 3));
    });

    test('parses the version after pub re-resolves the global package', () {
      const output = 'Resolving dependencies in '
          '`/home/user/.pub-cache/global_packages/webdev`...\n'
          'Downloading packages...\n'
          'No dependencies would change in '
          '`/home/user/.pub-cache/global_packages/webdev`.\n'
          'Building package executable...\n'
          'Built webdev:webdev.\n'
          '4.0.3\n'
          '\n';
      expect(parseWebdevVersionOutput(output), Version(4, 0, 3));
    });

    test('parses output with Windows line endings', () {
      expect(
        parseWebdevVersionOutput('Downloading packages...\r\n4.0.3\r\n'),
        Version(4, 0, 3),
      );
    });

    test('throws a FormatException with the full output if no version', () {
      const output = 'Downloading packages...\nBuilt webdev:webdev.\n';
      expect(
        () => parseWebdevVersionOutput(output),
        throwsA(isA<FormatException>().having((e) => e.message, 'message',
            contains('Downloading packages...\nBuilt webdev:webdev.'))),
      );
    });

    test('throws a FormatException for empty output', () {
      expect(() => parseWebdevVersionOutput(''), throwsFormatException);
    });
  });

  test('printWebdevServeHelp', () async {
    await activateWebdev(webdevCompatibility.toString());
    expect(printWebdevServeHelp(), completion(0));
  });
}
