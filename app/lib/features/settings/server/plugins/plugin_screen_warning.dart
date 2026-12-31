import 'package:flutter/material.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';

/// Tells an admin what a plugin with screens can reach, in its review and
/// on its page (web apps design §6).
class PluginScreenWarning extends StatelessWidget {
  const PluginScreenWarning({super.key});

  static const message =
      'This plugin has screens. They can run code from, and contact, any '
      'https website, which can see the IP address of everyone who opens '
      'them.';

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      padding: const EdgeInsets.all(OcSpace.s10),
      decoration: BoxDecoration(
        color: colors.hover,
        borderRadius: BorderRadius.circular(OcRadius.section),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(OcIcons.dns, size: 16, color: colors.text),
          ),
          const SizedBox(width: OcSpace.s8),
          Expanded(
            child: Text(
              message,
              style: OcText.small.copyWith(color: colors.text),
            ),
          ),
        ],
      ),
    );
  }
}
