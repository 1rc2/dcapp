import 'package:material_ui/material_ui.dart';

import '../../domain/entities/word_definition.dart';
import '../../domain/entities/word_item.dart';
import 'source_tag.dart';

enum DefinitionDensity { compact, full }

/// 释义堆叠：主释义在上，补充释义在下；顺序固定，字重由 [boldMode] 决定。
///
/// 对应 02 文档的 DefinitionStack 契约：
///   * 顺序：user_import > local_dict > ai；
///   * 主释义 15sp，补充 13sp；加粗只作用于主释义文本，不作用于标签；
///   * 缺失时显示 🔴 提示，不隐藏行；
///   * compact 模式补充最多 1 条，其余折叠为「+N 条」。
class DefinitionStack extends StatelessWidget {
  const DefinitionStack({
    super.key,
    required this.item,
    required this.boldMode,
    this.density = DefinitionDensity.full,
    this.onEdit,
  });

  final WordItem item;
  final BoldMode boldMode;
  final DefinitionDensity density;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final definitions = item.sortedDefinitions;
    if (definitions.isEmpty) {
      return Semantics(
        label: '释义缺失，请手动编辑',
        child: Row(
          children: [
            const Text('🔴', style: TextStyle(fontSize: 12)),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                '释义缺失，请手动编辑',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
            if (onEdit != null)
              TextButton(
                onPressed: onEdit,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('编辑'),
              ),
          ],
        ),
      );
    }

    final primary = definitions.first;
    final supplements = definitions.skip(1).toList(growable: false);
    final bold = primary.source.isBold(boldMode);
    final visibleSupplements =
        density == DefinitionDensity.compact ? supplements.take(1).toList() : supplements;
    final hiddenCount = supplements.length - visibleSupplements.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: primary.source == DefinitionSource.userImport
              ? '我的释义：${primary.text}'
              : '释义：${primary.text}',
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              Text(
                primary.text,
                maxLines: density == DefinitionDensity.compact ? 2 : null,
                overflow: density == DefinitionDensity.compact ? TextOverflow.ellipsis : null,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.5,
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              SourceTag(source: primary.source),
              if (onEdit != null && density == DefinitionDensity.full)
                InkWell(
                  onTap: onEdit,
                  child: Text(
                    '编辑',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (visibleSupplements.isNotEmpty) const SizedBox(height: 6),
        for (final supplement in visibleSupplements)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Container(
              padding: const EdgeInsets.only(left: 10),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                    width: 2,
                  ),
                ),
              ),
              child: Semantics(
                label: '补充，${_sourceLabel(supplement.source)}：${supplement.text}',
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    Text(
                      supplement.text,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.45,
                        fontWeight:
                            supplement.source.isBold(boldMode) ? FontWeight.w700 : FontWeight.w400,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    SourceTag(source: supplement.source),
                  ],
                ),
              ),
            ),
          ),
        if (hiddenCount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 12),
            child: Text(
              '还有 $hiddenCount 条补充释义',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
      ],
    );
  }

  static String _sourceLabel(DefinitionSource source) => switch (source) {
        DefinitionSource.userImport => '我导入',
        DefinitionSource.localDict => '内置词库',
        DefinitionSource.ai => 'AI',
      };
}
