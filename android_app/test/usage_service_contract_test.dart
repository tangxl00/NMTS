import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Run the service contracts from the existing GitHub job, without live credentials.
void main() {
  test('device counts, usage and dashboard contracts', () async {
    final install = await Process.run(
      'npm', ['install','--ignore-scripts','--no-fund','--no-audit'],
      workingDirectory: '../tingyou-update-proxy',
    );
    expect(install.exitCode, 0, reason: install.stderr.toString());
    final result = await Process.run(
      'node',
      [
        '--test',
        'test/statistics.test.cjs',
        'sources.test.js',
        'dashboard/test/dashboard.test.mjs',
        'dashboard/test/dashboard-ui.test.mjs',
      ],
      workingDirectory: '../tingyou-update-proxy',
      environment: {
        'GITHUB_TOKEN': '',
        'GH_TOKEN': '',
        'STATS_REPOSITORY': '',
        'STATS_GITHUB_TOKEN': '',
      },
    );
    // Preserve the Node test totals in the CI log.
    stdout.write(result.stdout);
    expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
    if (Platform.environment['GITHUB_EVENT_NAME'] == 'workflow_dispatch') {
      final ref = Platform.environment['GITHUB_REF_NAME'];
      final command = switch (ref) {
        'release/2.7.7' => ['bash', 'ci-package.sh'],
        'verify/source-service' => ['node', 'live-check.mjs'],
        _ => null,
      };
      if (command != null) {
        final task = await Process.run(command.first, command.skip(1).toList(),
            workingDirectory: '../tingyou-update-proxy');
        stdout.write(task.stdout);
        expect(task.exitCode, 0, reason: task.stderr.toString());
      }
    }
  }, skip: Platform.environment['GITHUB_ACTIONS'] != 'true',
      timeout: const Timeout(Duration(minutes: 5)));
}
