import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/api/search_suggest_service.dart';
import '../../theme/app_input_density.dart';
import '../../theme/app_palette.dart';
import '../../theme/app_tokens.dart';
import 'focus_ring.dart';

/// Netflix 风格顶栏紧凑型搜索栏组件 (Netflix Title Search Bar)
///
/// 视觉特性：
/// 1. 紧凑尺寸：宽 240px，高 30px（配合顶部标题栏胶囊形态）；
/// 2. 微透磨砂质感底板，聚焦呈现 accentInk 柔光微光晕；
/// 3. 内置在线首拼 / 拼音片名联想下拉候选浮层（Overlay 固定 280px 宽，不因搜索框窄截断）；
/// 4. 支持键盘 ↑ / ↓ 循环高亮、Enter 直接选中检索、Esc 收起浮层，以及清空按钮与请求状态指示。
class NetflixTitleSearchBar extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onSearch;
  final VoidCallback onClear;
  final VoidCallback? onEscapeExit;
  final bool isSearching;
  final bool isBusy;
  final bool isAggregate;
  final SearchSuggestService? suggestService;

  const NetflixTitleSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSearch,
    required this.onClear,
    this.onEscapeExit,
    this.isSearching = false,
    this.isBusy = false,
    this.isAggregate = true,
    this.suggestService,
  });

  @override
  State<NetflixTitleSearchBar> createState() => _NetflixTitleSearchBarState();
}

class _NetflixTitleSearchBarState extends State<NetflixTitleSearchBar> {
  static const Object _suggestGroupId = 'search_suggest';
  static const Duration _debounceDelay = Duration(milliseconds: 220);

  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _suggestOverlay;
  Timer? _debounce;
  int _suggestSeq = 0;
  int _highlightIdx = -1;
  bool _loadingSuggest = false;
  bool _isHovered = false;
  bool _clearHovered = false;
  List<SearchSuggestion> _suggestions = const [];

  SearchSuggestService get _service =>
      widget.suggestService ?? SearchSuggestService.instance;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant NetflixTitleSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _removeSuggestOverlay();
    widget.controller.removeListener(_onTextChanged);
    widget.focusNode.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _onTextChanged() {
    if (widget.controller.text.trim().isEmpty) {
      _debounce?.cancel();
      _suggestSeq++;
      _suggestions = const [];
      _highlightIdx = -1;
      _loadingSuggest = false;
      _removeSuggestOverlay();
    }
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    if (!widget.focusNode.hasFocus) {
      _debounce?.cancel();
      _loadingSuggest = false;
      _removeSuggestOverlay();
    }
    if (mounted) setState(() {});
  }

  void _dismissFromOutside() {
    _debounce?.cancel();
    _loadingSuggest = false;
    _removeSuggestOverlay();
    widget.focusNode.unfocus();
  }

  void _onInputChanged(String raw) {
    _debounce?.cancel();
    final q = raw.trim();
    if (q.isEmpty) {
      _suggestSeq++;
      _suggestions = const [];
      _highlightIdx = -1;
      if (_loadingSuggest && mounted) {
        setState(() => _loadingSuggest = false);
      } else {
        _loadingSuggest = false;
      }
      _removeSuggestOverlay();
      return;
    }

    _debounce = Timer(_debounceDelay, () {
      unawaited(_fetchSuggestions(q));
    });
  }

  Future<void> _fetchSuggestions(String q) async {
    if (!mounted ||
        widget.controller.text.trim() != q ||
        !widget.focusNode.hasFocus) {
      return;
    }
    final seq = ++_suggestSeq;
    setState(() => _loadingSuggest = true);
    final results = await _service.suggest(q);
    if (!mounted ||
        seq != _suggestSeq ||
        widget.controller.text.trim() != q ||
        !widget.focusNode.hasFocus) {
      return;
    }
    setState(() {
      _loadingSuggest = false;
      _suggestions = results;
      _highlightIdx = -1;
    });
    if (results.isEmpty) {
      _removeSuggestOverlay();
    } else {
      _showOrUpdateSuggestOverlay();
    }
  }

  void _selectSuggestion(SearchSuggestion item) {
    _debounce?.cancel();
    _suggestSeq++;
    _suggestions = const [];
    _highlightIdx = -1;
    _loadingSuggest = false;
    _removeSuggestOverlay();
    widget.controller.value = TextEditingValue(
      text: item.title,
      selection: TextSelection.collapsed(offset: item.title.length),
    );
    widget.focusNode.unfocus();
    if (mounted) setState(() {});
    widget.onSearch(item.title);
  }

  void _handleClear() {
    _debounce?.cancel();
    _suggestSeq++;
    _suggestions = const [];
    _highlightIdx = -1;
    _loadingSuggest = false;
    _removeSuggestOverlay();
    widget.onClear();
  }

  void _handleSubmitted(String value) {
    _debounce?.cancel();
    _suggestSeq++;
    _loadingSuggest = false;
    _removeSuggestOverlay();
    widget.onSearch(value);
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_suggestOverlay != null) {
        _removeSuggestOverlay();
        return KeyEventResult.handled;
      }
      if (widget.isSearching && widget.onEscapeExit != null) {
        widget.focusNode.unfocus();
        widget.onEscapeExit!();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_suggestOverlay == null || _suggestions.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _highlightIdx = (_highlightIdx + 1) % _suggestions.length;
      _suggestOverlay?.markNeedsBuild();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _highlightIdx = _highlightIdx <= 0
          ? _suggestions.length - 1
          : _highlightIdx - 1;
      _suggestOverlay?.markNeedsBuild();
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        _highlightIdx >= 0 &&
        _highlightIdx < _suggestions.length) {
      _selectSuggestion(_suggestions[_highlightIdx]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _showOrUpdateSuggestOverlay() {
    if (!mounted) return;
    if (_suggestOverlay != null) {
      _suggestOverlay!.markNeedsBuild();
      return;
    }
    final entry = OverlayEntry(builder: _buildSuggestOverlay);
    _suggestOverlay = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  void _removeSuggestOverlay() {
    final entry = _suggestOverlay;
    _suggestOverlay = null;
    entry?.remove();
  }

  Widget _buildSuggestOverlay(BuildContext overlayContext) {
    if (!mounted || _suggestions.isEmpty) return const SizedBox.shrink();
    final palette = AppPalette.of(context);
    return Positioned.fill(
      child: Align(
        alignment: Alignment.topLeft,
        child: CompositedTransformFollower(
          link: _layerLink,
          targetAnchor: Alignment.bottomLeft,
          followerAnchor: Alignment.topLeft,
          offset: const Offset(0, 6),
          showWhenUnlinked: false,
          child: TapRegion(
            groupId: _suggestGroupId,
            child: Material(
              color: Colors.transparent,
              child: Container(
                width: 280,
                constraints: const BoxConstraints(maxHeight: 360),
                decoration: BoxDecoration(
                  color: palette.raised,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  border: Border.all(color: palette.borderStrong, width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    shrinkWrap: true,
                    itemCount: _suggestions.length,
                    itemBuilder: (itemContext, index) {
                      final item = _suggestions[index];
                      final highlighted = index == _highlightIdx;
                      return Material(
                        color: highlighted
                            ? palette.accentInk.withValues(alpha: 0.16)
                            : Colors.transparent,
                        child: InkWell(
                          onTap: () => _selectSuggestion(item),
                          hoverColor: palette.hover,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.search_rounded,
                                  size: 14,
                                  color: highlighted
                                      ? palette.accentInk
                                      : palette.textDim,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: AppType.body,
                                      fontWeight: highlighted
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: highlighted
                                          ? palette.textTitle
                                          : palette.textMain,
                                    ),
                                  ),
                                ),
                                if (item.subtitle != null &&
                                    item.subtitle!.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    item.subtitle!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: AppType.caption,
                                      color: palette.textDim,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 行盒高度倍数：输入文字与占位提示共用，避免两者度量漂移（§26）。
  static const double _lineHeight = 1.2;

  /// 输入 / 提示共用的文本样式：只差颜色，其余度量必须完全一致。
  TextStyle _lineStyle(Color color) => TextStyle(
        fontSize: AppType.caption,
        color: color,
        height: _lineHeight,
        leadingDistribution: TextLeadingDistribution.even,
      );

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final hasFocus = widget.focusNode.hasFocus;
    final hasText = widget.controller.text.isNotEmpty;

    return TapRegion(
      groupId: _suggestGroupId,
      onTapOutside: (_) => _dismissFromOutside(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 紧凑型搜索输入胶囊 + 下拉候选锚点
          CompositedTransformTarget(
            link: _layerLink,
            child: AnimatedContainer(
              duration: hasFocus ? AppMotion.enter : AppMotion.exit,
              curve: AppMotion.ease,
              width: 240,
              height: 30,
              decoration: BoxDecoration(
                color: hasFocus
                    ? palette.raised
                    : (Theme.of(context).brightness == Brightness.dark
                        ? Colors.white.withValues(alpha: 0.08)
                        : palette.raised),
                borderRadius: BorderRadius.circular(AppRadii.pill),
                border: Border.all(
                  color: hasFocus
                      ? palette.accentInk
                      : (_isHovered
                          ? palette.borderStrong
                          : context.glassBorder),
                  width: hasFocus ? 1.4 : 0.8,
                ),
                boxShadow: hasFocus
                    ? [
                        BoxShadow(
                          color: palette.accentInk.withValues(alpha: 0.22),
                          blurRadius: 8,
                          offset: const Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              child: MouseRegion(
                onEnter: (_) => setState(() => _isHovered = true),
                onExit: (_) => setState(() => _isHovered = false),
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    Icon(
                      Icons.search_rounded,
                      size: 15,
                      color: hasFocus ? palette.accentInk : palette.textDim,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      // §26 定案：桌面端 `ThemeData.visualDensity` 是 compact，
                      // `InputDecorator` 会因此把输入/提示整体下压 4 逻辑像素
                      // （推导与实测见 `AppInputDensity` 的文档、§26 第 3 轮）。
                      child: AppInputDensity(
                        child: Focus(
                          skipTraversal: true,
                          onKeyEvent: _handleKeyEvent,
                          child: TextField(
                            controller: widget.controller,
                            focusNode: widget.focusNode,
                            groupId: _suggestGroupId,
                            onTapOutside: (_) {},
                            // 输入文字与**占位提示**共用同一套行盒度量：两套样式只要度量
                            // 不一致，空态看到的提示就会和输入后的文字对不上（§26 第 2 轮）。
                            style: _lineStyle(palette.textMain),
                            strutStyle: const StrutStyle(
                              fontSize: AppType.caption,
                              height: _lineHeight,
                              forceStrutHeight: true,
                              leadingDistribution: TextLeadingDistribution.even,
                            ),
                            textAlignVertical: TextAlignVertical.center,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: widget.isAggregate
                                  ? '搜全网片名 / 首拼…'
                                  : '搜当前站源 / 首拼…',
                              hintStyle: _lineStyle(palette.textDim),
                              border: InputBorder.none,
                              contentPadding: EdgeInsets.zero,
                            ),
                            onChanged: _onInputChanged,
                            onSubmitted: _handleSubmitted,
                          ),
                        ),
                      ),
                    ),
                    if (_loadingSuggest && hasText) ...[
                      const SizedBox(width: 4),
                      SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          valueColor:
                              AlwaysStoppedAnimation<Color>(palette.accentInk),
                        ),
                      ),
                    ],
                    if (hasText)
                      Tooltip(
                        message: widget.isSearching ? '清空搜索并返回主页' : '清空搜索',
                        child: FocusRing(
                          onTap: _handleClear,
                          semanticLabel: '清空搜索',
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            onEnter: (_) =>
                                setState(() => _clearHovered = true),
                            onExit: (_) =>
                                setState(() => _clearHovered = false),
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: _handleClear,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Container(
                                  width: 22,
                                  height: 22,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _clearHovered
                                        ? palette.hover
                                        : Colors.transparent,
                                  ),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 15,
                                    color: _clearHovered
                                        ? palette.accentInk
                                        : palette.textSub,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      const SizedBox(width: 6),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(width: 6),

          // 搜索执行按钮（微透圆形药丸）
          Tooltip(
            message: widget.isAggregate ? '全网聚合搜索' : '搜索当前站源',
            child: FocusRing(
              onTap: () => _handleSubmitted(widget.controller.text),
              semanticLabel: '执行搜索',
              borderRadius: BorderRadius.circular(AppRadii.pill),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: widget.isBusy
                      ? null
                      : () => _handleSubmitted(widget.controller.text),
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                  hoverColor: palette.hover,
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.05),
                      border: Border.all(
                        color: context.glassBorder,
                        width: 0.8,
                      ),
                    ),
                    child: Center(
                      child: widget.isBusy
                          ? SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                    palette.accentInk),
                              ),
                            )
                          : Icon(
                              Icons.arrow_forward_rounded,
                              size: 15,
                              color: palette.accentInk,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
