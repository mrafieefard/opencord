import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/updates/restart_note.dart';

import '../../support/fake_updates.dart';

/// The fixtures the Rust side's tests read.
const _restartFixture = '../crates/opencord-update/tests/fixtures/restart.json';
const _coverFixture = '../crates/opencord-launcher/tests/fixtures/cover.rgba';

void main() {
  test('the_restart_note_round_trips_the_shared_fixture', () {
    // Fails if `RestartNote` names a field differently from
    // `opencord_update::restart::RestartNote` (the launcher wouldn't read
    // what the app writes), or drops one on the way back.
    final json = jsonDecode(File(_restartFixture).readAsStringSync());
    final note = RestartNote.fromJson(json);
    expect(note, isNotNull);
    expect(note!.from, '0.0.1');
    expect(note.to, '0.0.2');
    expect(note.at, 1700000000000);
    expect(note.voice?.serverKey, 'srv123');
    expect(note.voice?.channelId, 456);
    expect(note.voice?.muted, isTrue);
    expect(note.voice?.deafened, isFalse);
    expect(note.window?.width, 1280);
    expect(note.cover, isTrue);
    expect(note.toJson(), json);
  });

  test('the note keeps every tab and call', () {
    // Fails if a tab, its text place, its call's flags or Hear, the front
    // tab, or which call was live is lost on the way to the file and back.
    const open = VoiceTabsState(
      tabs: [
        VoiceTab(id: 1, text: TextChannelPlace('srv', 10)),
        VoiceTab(id: 4, text: ConversationPlace('peer-1')),
        VoiceTab(id: 6, text: FriendsPlace()),
      ],
      front: 4,
    );
    const calls = VoiceCallsState(
      byTab: {
        1: OwnCall(
          tabId: 1,
          serverKey: 'srv',
          channelId: 12,
          muted: true,
          deafened: true,
          hear: true,
        ),
        6: OwnCall(tabId: 6, serverKey: 'other', channelId: 3, muted: true),
      },
    );

    final (:tabs, :front) = tabNotesOf(open, calls);
    final note = RestartNote(
      from: '0.0.1',
      to: '0.0.2',
      at: 1,
      cover: false,
      tabs: tabs,
      front: front,
    );
    final back = RestartNote.fromJson(jsonDecode(jsonEncode(note.toJson())));

    expect(front, 1);
    expect(tabs, const [
      TabNote(
        text: TextChannelPlace('srv', 10),
        // Under the deafen, the mute to go back to (false).
        call: VoiceNote(serverKey: 'srv', channelId: 12, deafened: true),
        hear: true,
        // The calls' front tab (1) holds it: live.
        live: true,
      ),
      TabNote(text: ConversationPlace('peer-1')),
      TabNote(
        text: FriendsPlace(),
        call: VoiceNote(serverKey: 'other', channelId: 3, muted: true),
      ),
    ]);
    expect(back?.tabs, tabs);
    expect(back?.front, 1);
  });

  test('an old single-call note restores as one tab', () {
    // Fails if a note from before tabs (only `voice`) loses its call.
    final json = jsonDecode(File(_restartFixture).readAsStringSync());
    final note = RestartNote.fromJson(json)!;

    expect(note.tabs, isEmpty);
    expect(note.allTabs, [TabNote(call: note.voice)]);
    expect(note.front, 0);
  });

  test('the_rgba_header_matches_the_launchers', () {
    // Fails if `encodeCover` writes another magic, word order or byte
    // order than `cover.rs` reads (the same bytes its own test reads).
    final fixture = File(_coverFixture).readAsBytesSync();
    final encoded = encodeCover(
      CoverPicture(width: 3, height: 2, stride: 16, rows: fixture.sublist(16)),
    );
    expect(encoded, fixture);
  });

  test('a_note_is_fresh_for_2_minutes', () {
    // Fails if `isFresh` differs from `RestartNote::is_fresh`: under
    // `RESTART_FOR` fresh, at it not, and one from the future fresh.
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    RestartNote at(Duration ago) => RestartNote(
      from: '0.0.1',
      to: '0.0.2',
      at: now.subtract(ago).millisecondsSinceEpoch,
      cover: true,
    );
    expect(
      at(
        const Duration(minutes: 2) - const Duration(milliseconds: 1),
      ).isFresh(now),
      isTrue,
    );
    expect(at(const Duration(minutes: 2)).isFresh(now), isFalse);
    expect(at(const Duration(minutes: -5)).isFresh(now), isTrue);
  });

  test('an_unreadable_note_is_removed_with_the_cover_files', () {
    // Fails if `takeRestartNote` keeps a broken `restart.json`, which every
    // later start would trip on, or the cover files beside it.
    final root = Directory.systemTemp.createTempSync('note');
    addTearDown(() => root.deleteSync(recursive: true));
    final files = HandoffFiles(root);
    files.restart.writeAsStringSync('{not json');
    files.coverImage.writeAsBytesSync(const [1]);
    final installation = FakeUpdateInstallation(root: root);
    expect(takeRestartNote(installation, DateTime.now()), isNull);
    expect(files.restart.existsSync(), isFalse);
    expect(files.coverImage.existsSync(), isFalse);
  });
}
