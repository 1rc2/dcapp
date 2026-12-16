import 'package:material_ui/material_ui.dart';

import '../../domain/entities/word_definition.dart';

/// 来源标签：字重之外的第二条信息通道，关闭加粗后仍能区分来源。
class SourceTag extends StatelessWidget {
  const SourceTag({super.key, required this.source});

  final DefinitionSource source;

  String get _label => switch (source) {
        DefinitionSource.userImport => '我导入',
        DefinitionSource.localDict => '内置词库',
        DefinitionSource.ai => 'AI',
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = switch (source) {
      DefinitionSource.userImport => (
          scheme.primary.withValues(alpha: 0.12),
          scheme.primary,
        ),
      DefinitionSource.localDict => (
          scheme.onSurface.withValues(alpha: 0.08),
          scheme.onSurfaceVariant,
        ),
      DefinitionSource.ai => (
          scheme.tertiary.withValues(alpha: 0.12),
          scheme.tertiary,
        ),
    };
    return Semantics(
      label: '来源：$_label',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          _label,
          style: TextStyle(fontSize: 10, height: 1.2, color: foreground),
        ),
      ),
    );
  }
}
