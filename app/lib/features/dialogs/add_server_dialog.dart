import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/format.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/links/app_links.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/inline_error.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_spinner.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/text_menu.dart';

/// Opens the add server dialog (§4.11).
/// [link] fills in the address, for invite links opened from outside. [from]
/// is the button that opened it, and [fromChild] its look: the dialog grows
/// out of it.
Future<void> showAddServer(
  BuildContext context, {
  String? link,
  Rect? from,
  Widget? fromChild,
}) => showOcDialog<void>(
  context: context,
  from: from,
  fromChild: fromChild,
  builder: (context) => AddServerDialog(link: link),
);

enum _Step { input, verify, connecting }

/// One dialog, three steps (§4.11): the link or address (an owner link
/// makes you the server's owner), verifying the fingerprint when the link
/// has none, and connecting. It closes on the new server.
class AddServerDialog extends ConsumerStatefulWidget {
  const AddServerDialog({super.key, this.link});

  static const double width = 480;

  /// Filled in at the start.
  final String? link;

  @override
  ConsumerState<AddServerDialog> createState() => _AddServerDialogState();
}

class _AddServerDialogState extends ConsumerState<AddServerDialog> {
  late final _link = TextEditingController(text: widget.link);
  var _step = _Step.input;
  var _busy = false;
  String? _error;
  ServerNeedsTrust? _trust;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  OpencordRepository get _repository => ref.read(repositoryProvider);

  /// The host the input names, for "Connecting to host…".
  String get _host {
    final address = _trust?.address ?? _link.text.trim();
    final match = RegExp(
      r'^(?:opencords?://)?([^/:#?\s]+)',
      caseSensitive: false,
    ).firstMatch(address);
    return match?.group(1) ?? address;
  }

  Future<void> _join() async {
    final input = _link.text.trim();
    if (input.isEmpty) {
      setState(() => _error = 'Paste an invite link or an address.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    await _add(input, onFail: _Step.input);
  }

  Future<void> _trustAndConnect() async {
    final trust = _trust;
    if (trust == null) return;
    setState(() {
      _step = _Step.connecting;
      _error = null;
    });
    try {
      await _repository.trustFingerprint(trust.address, trust.fingerprint);
    } on RepoException catch (error) {
      _fail(error.message, _Step.verify);
      return;
    }
    await _add(_link.text.trim(), onFail: _Step.verify);
  }

  Future<void> _add(String input, {required _Step onFail}) async {
    try {
      final result = await _repository.addServer(input);
      if (!mounted) return;
      switch (result) {
        case ServerAdded(:final server):
          ref.read(navigationProvider.notifier).openServer(server.key);
          Navigator.pop(context);
        case ServerNeedsTrust():
          setState(() {
            _trust = result;
            _step = _Step.verify;
            _busy = false;
          });
      }
    } on RepoException catch (error) {
      _fail(error.message, onFail);
    }
  }

  void _fail(String message, _Step step) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _step = step;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) => switch (_step) {
    _Step.input => _input(context),
    _Step.verify => _verify(context),
    _Step.connecting => OcDialog(
      title: 'Add a server',
      width: AddServerDialog.width,
      child: Row(
        children: [
          const OcSpinner(),
          const SizedBox(width: OcSpace.s12),
          Expanded(child: Text('Connecting to $_host…')),
        ],
      ),
    ),
  };

  Widget _input(BuildContext context) {
    final colors = context.oc;
    return OcDialog(
      title: 'Add a server',
      width: AddServerDialog.width,
      actions: [
        OcButton(label: 'Cancel', onPressed: () => Navigator.pop(context)),
        OcButton.primary(label: 'Join', busy: _busy, onPressed: _join),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            "Paste an invite link, your server's owner link, or its address.",
          ),
          const SizedBox(height: OcSpace.s12),
          OcTextField(
            controller: _link,
            autofocus: true,
            hint: 'opencord://host/invite/…  or  host[:port]',
            semanticLabel: 'Invite link or address',
            onSubmitted: (_) => _join(),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: OcSpace.s10),
            InlineError(error),
          ],
          ValueListenableBuilder(
            valueListenable: _link,
            builder: (context, _, _) => parseAppLink(_link.text) is OwnerAppLink
                ? Padding(
                    padding: const EdgeInsets.only(top: OcSpace.s10),
                    child: Text(
                      "This link makes you the server's owner. It works once.",
                      style: OcText.small.copyWith(color: colors.textMuted),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _verify(BuildContext context) {
    final colors = context.oc;
    final trust = _trust!;
    return OcDialog(
      title: 'Verify server',
      width: AddServerDialog.width,
      // Focus on Cancel: Enter (or one held from the step before) must not
      // trust a fingerprint no one compared.
      actions: [
        OcButton(
          label: 'Cancel',
          autofocus: true,
          onPressed: () => Navigator.pop(context),
        ),
        OcButton.primary(
          label: 'Trust and connect',
          onPressed: _trustAndConnect,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${trust.address} has no fingerprint in its address. Compare '
            'this with the fingerprint the server owner shared with you.',
          ),
          const SizedBox(height: OcSpace.s12),
          Container(
            padding: const EdgeInsets.all(OcSpace.s12),
            decoration: BoxDecoration(
              color: colors.chat,
              borderRadius: BorderRadius.circular(OcRadius.input),
              border: Border.all(color: colors.border),
            ),
            child: SelectableText(
              groupedFingerprint(trust.fingerprint),
              style: OcText.mono.copyWith(color: colors.text),
              contextMenuBuilder: ocTextMenu,
            ),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: OcSpace.s10),
            InlineError(error),
          ],
        ],
      ),
    );
  }
}
