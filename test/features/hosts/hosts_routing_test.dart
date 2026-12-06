import 'package:conduit/core/theme/theme_controller.dart';
import 'package:conduit/features/app_lock/presentation/app_lock_controller.dart';
import 'package:conduit/features/backup/data/app_backup_service.dart';
import 'package:conduit/features/hosts/domain/saved_host.dart';
import 'package:conduit/features/hosts/presentation/hosts_controller.dart';
import 'package:conduit/features/hosts/presentation/hosts_page.dart';
import 'package:conduit/features/hosts/presentation/widgets/host_card.dart';
import 'package:conduit/features/local_shell/presentation/local_shell_controller.dart';
import 'package:conduit/features/sftp/domain/sftp_entry.dart';
import 'package:conduit/features/sftp/domain/sftp_session.dart';
import 'package:conduit/features/sftp/presentation/sftp_browser_page.dart';
import 'package:conduit/features/terminal/domain/ssh_terminal_session.dart';
import 'package:conduit/features/terminal/presentation/host_key_prompt_coordinator.dart';
import 'package:conduit/features/terminal/presentation/terminal_page.dart';
import 'package:conduit/features/terminal/presentation/terminal_workspace_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_doubles.dart';

class _LocalShellController extends LocalShellController {
  @override
  bool get isChecking => false;

  @override
  Future<void> refresh() async {}
}

class _TerminalRepository extends CompletingTerminalRepository {
  final connectedHosts = <SavedHost>[];

  @override
  Future<SshTerminalSession> connect(
    SavedHost host, {
    required int columns,
    required int rows,
  }) {
    connectedHosts.add(host);
    return super.connect(host, columns: columns, rows: rows);
  }
}

class _SftpSession extends FakeSftpSession {
  _SftpSession()
    : super(
        home: '/home/user',
        tree: {
          '/home/user': [
            const SftpEntry(
              name: 'routing-proof.txt',
              path: '/home/user/routing-proof.txt',
              kind: SftpEntryKind.file,
            ),
          ],
        },
      );

  int closeCount = 0;

  @override
  Future<void> close() async => closeCount++;
}

class _SftpRepository extends FakeSftpRepository {
  _SftpRepository(super.session);

  final connectedHosts = <SavedHost>[];

  @override
  Future<SftpSession> connect(SavedHost host) {
    connectedHosts.add(host);
    return super.connect(host);
  }
}

void main() {
  const cases = {
    'tapping an SFTP-only host opens files without a terminal session': (
      sftpOnly: true,
      action: 'primary',
    ),
    'tapping a normal host opens the terminal workspace instead of files': (
      sftpOnly: false,
      action: 'primary',
    ),
    'ordinary hosts retain the separate Files action': (
      sftpOnly: false,
      action: 'files',
    ),
    'duplicating an SFTP-only host with secrets preserves its mode': (
      sftpOnly: true,
      action: 'Copy secrets',
    ),
    'duplicating an SFTP-only host without secrets preserves its mode': (
      sftpOnly: true,
      action: 'Without secrets',
    ),
    'SFTP-only host cards ignore matching terminal sessions for active styling':
        (sftpOnly: true, action: 'styling'),
    'normal host cards retain active styling for matching terminal sessions': (
      sftpOnly: false,
      action: 'styling',
    ),
  };
  for (final testCase in cases.entries) {
    final sftpOnly = testCase.value.sftpOnly;
    final action = testCase.value.action;
    testWidgets(testCase.key, (tester) async {
      // TerminalPage toggles the native wakelock; routing needs no device plugin.
      const wakelockChannel =
          'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
      tester.binding.defaultBinaryMessenger.setMockMessageHandler(
        wakelockChannel,
        (_) async =>
            const StandardMessageCodec().encodeMessage(<Object?>[null]),
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMessageHandler(
          wakelockChannel,
          null,
        );
      });

      final host = buildHost('routing').copyWith(
        sftpOnly: sftpOnly,
        useMosh: sftpOnly,
        predictiveEchoEnabled: sftpOnly,
        startTmuxOnConnect: sftpOnly,
      );
      final hostsRepository = FakeHostsRepository()..persisted = [host];
      final hosts = HostsController(hostsRepository);
      final terminalRepository = _TerminalRepository();
      final workspace = TerminalWorkspaceController(terminalRepository);
      final localShell = _LocalShellController();
      final theme = ThemeController(InMemoryThemePreferences());
      final lock = AppLockController(AlwaysAuthenticates());
      final prompts = HostKeyPromptCoordinator();
      final verifier = NoopVerifier();
      final session = _SftpSession();
      final sftpRepository = _SftpRepository(session);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await workspace.closeAll();
        workspace.dispose();
        hosts.dispose();
        localShell.dispose();
        theme.dispose();
        lock.dispose();
        prompts.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: HostsPage(
            hostsController: hosts,
            lockController: lock,
            terminalRepository: terminalRepository,
            workspaceController: workspace,
            localShellController: localShell,
            themeController: theme,
            hostKeyVerifier: verifier,
            promptCoordinator: prompts,
            sftpRepository: sftpRepository,
            backupService: AppBackupService(
              hostsController: hosts,
              themeController: theme,
              hostKeyVerifier: verifier,
            ),
            fileExport: RecordingFileExport(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(workspace.sessions, isEmpty);
      if (action == 'styling') {
        workspace.open(host);
        await tester.pumpAndSettle();
      }

      await tester.scrollUntilVisible(
        find.text(host.name),
        300,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      if (action == 'styling') {
        final card = tester.widget<HostCard>(find.byType(HostCard));
        expect(card.active, !sftpOnly);
        expect(workspace.sessions.single.host.id, host.id);
        expect(terminalRepository.connectedHosts, isEmpty);
        return;
      }
      if (action == 'Copy secrets' || action == 'Without secrets') {
        await tester.tap(find.byTooltip('Machine options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Duplicate'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        final duplicate = hostsRepository.persisted.singleWhere(
          (candidate) => candidate.id != host.id,
        );
        expect(duplicate.sftpOnly, isTrue);
        expect(duplicate.name, '${host.name} Copy');
        expect(
          duplicate.password,
          action == 'Copy secrets' ? host.password : '',
        );
        expect(workspace.sessions, isEmpty);
        expect(terminalRepository.connectedHosts, isEmpty);
        return;
      }
      if (action == 'files') {
        await tester.tap(find.byTooltip('Machine options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Files'));
      } else {
        await tester.tap(find.text(host.name));
      }
      await tester.pump();
      // Let the security-key status stream finish cancellation.
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();

      if (sftpOnly || action == 'files') {
        expect(find.byType(SftpBrowserPage), findsOneWidget);
        expect(find.text('routing-proof.txt'), findsOneWidget);
        expect(sftpRepository.connectedHosts.map((host) => host.id), [host.id]);
        expect(workspace.sessions, isEmpty);
        expect(terminalRepository.connectedHosts, isEmpty);
        expect(find.byType(TerminalPage), findsNothing);

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        expect(find.byType(HostsPage), findsOneWidget);
        expect(find.byType(SftpBrowserPage), findsNothing);
        expect(session.closeCount, 1);
        expect(workspace.sessions, isEmpty);
        expect(terminalRepository.connectedHosts, isEmpty);
      } else {
        expect(find.byType(TerminalPage), findsOneWidget);
        expect(workspace.sessions.single.host.id, host.id);
        expect(terminalRepository.connectedHosts.map((host) => host.id), [
          host.id,
        ]);
        expect(sftpRepository.connectedHosts, isEmpty);
        expect(find.byType(SftpBrowserPage), findsNothing);
      }
    });
  }
}
