import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../api/douban_repository.dart';
import 'data_directory_manager.dart';

/// 异步信号量：用于限制指定域名的并发下载数。
class AsyncSemaphore {
  AsyncSemaphore(this.maxConcurrent) : assert(maxConcurrent > 0);

  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  @visibleForTesting
  int get activeCount => _active;

  @visibleForTesting
  int get waitingCount => _waiters.length;

  Future<T> run<T>(Future<T> Function() action) async {
    await _acquire();
    try {
      return await action();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() {
    if (_active < maxConcurrent) {
      _active++;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waiters.addLast(completer);
    return completer.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
    } else {
      _active--;
    }
  }
}

/// 海报下载并发控制器：仅对豆瓣图床（`*.douban.com` / `*.doubanio.com`）
/// 限制最多 6 个并发下载，其他站源保持完全放开并发。
class PosterDownloadLimiter {
  static const int doubanMaxConcurrent = 6;

  static final PosterDownloadLimiter instance = PosterDownloadLimiter();

  PosterDownloadLimiter({int maxDoubanConcurrent = doubanMaxConcurrent})
      : _doubanSemaphore = AsyncSemaphore(maxDoubanConcurrent);

  final AsyncSemaphore _doubanSemaphore;

  @visibleForTesting
  int get doubanActiveCount => _doubanSemaphore.activeCount;

  Future<T> run<T>(String url, Future<T> Function() action) {
    if (DoubanRepository.isDoubanPoster(url)) {
      return _doubanSemaphore.run(action);
    }
    return action();
  }
}

/// 海报磁盘缓存盘点统计。
class PosterDiskCacheStats {
  final int fileCount;
  final int totalBytes;

  const PosterDiskCacheStats({
    this.fileCount = 0,
    this.totalBytes = 0,
  });
}

/// 海报磁盘缓存自动淘汰结果。
class PosterCachePruneResult {
  final int expiredDeleted;
  final int lruDeleted;
  final int bytesFreed;
  final int remainingFiles;
  final int remainingBytes;

  const PosterCachePruneResult({
    this.expiredDeleted = 0,
    this.lruDeleted = 0,
    this.bytesFreed = 0,
    this.remainingFiles = 0,
    this.remainingBytes = 0,
  });

  int get totalDeleted => expiredDeleted + lruDeleted;
}

/// 统一海报磁盘持久化缓存（豆瓣海报与全站海报共用）。
///
/// - 缓存路径：`<dataDir>/cache/posters/<sha256>.img`；
/// - 未初始化数据目录时（如未配置磁盘路径的 Widget 测试），所有读写均安全降级为空操作；
/// - 写盘采用「写临时文件 + 原子 rename」，避免并发写坏缓存；
/// - 命中缓存且距上次修改超过 12 小时时刷新 `lastModified`，用于精确 LRU 淘汰。
class PosterDiskCache {
  static const Duration touchInterval = Duration(hours: 12);
  static const double lruTargetRatio = 0.9;
  static int _tempSequence = 0;

  static final PosterDiskCache instance = PosterDiskCache();

  final Future<Directory?> Function() _directory;
  final DateTime Function() _clock;
  final int _pid;

  PosterDiskCache({
    Future<Directory?> Function()? directory,
    DateTime Function()? clock,
    int? currentPid,
  })  : _directory = directory ?? defaultDirectory,
        _clock = clock ?? DateTime.now,
        _pid = currentPid ?? pid;

  /// 默认缓存目录；未初始化 [DataDirectoryManager] 时返回 null，避免误写真实 AppData。
  static Future<Directory?> defaultDirectory() async {
    if (DataDirectoryManager.status == null) return null;
    return Directory(
      p.join(DataDirectoryManager.currentPath, 'cache', 'posters'),
    );
  }

  /// 按 URL 计算 SHA-256 缓存文件名（`<sha256>.img`）。
  static String fileNameForUrl(String url) {
    final digest = sha256.convert(utf8.encode(url)).toString();
    return '$digest.img';
  }

  static bool _isTempFileName(String name) => name.contains('.tmp-');

  Future<Directory?> _resolveDirectory() async {
    try {
      return await _directory();
    } catch (_) {
      return null;
    }
  }

  /// 从磁盘读取已缓存图片字节；不存在、为空或读取失败返回 null。
  Future<Uint8List?> read(String url) async {
    if (url.isEmpty) return null;
    final dir = await _resolveDirectory();
    if (dir == null) return null;
    final file = File(p.join(dir.path, fileNameForUrl(url)));
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
        return null;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final now = _clock();
      if (now.difference(stat.modified) > touchInterval) {
        try {
          await file.setLastModified(now);
        } catch (_) {
          // 刷新访问时间失败不影响本次读图。
        }
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// 原子写入已验证解码成功的图片字节。
  Future<void> write(String url, Uint8List bytes) async {
    if (url.isEmpty || bytes.isEmpty) return;
    final dir = await _resolveDirectory();
    if (dir == null) return;
    File? temp;
    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final targetPath = p.join(dir.path, fileNameForUrl(url));
      temp = File('$targetPath.tmp-$_pid-${++_tempSequence}');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(targetPath);
    } catch (_) {
      // 写盘失败不阻断内存图片展示。
    } finally {
      if (temp != null) {
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
      }
    }
  }

  /// 删除指定 URL 的缓存文件（例如解码失败时自动剔除坏图）。
  Future<void> remove(String url) async {
    if (url.isEmpty) return;
    final dir = await _resolveDirectory();
    if (dir == null) return;
    final file = File(p.join(dir.path, fileNameForUrl(url)));
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// 只读盘点当前海报磁盘缓存的文件数与总字节数。
  Future<PosterDiskCacheStats> inspect() async {
    final dir = await _resolveDirectory();
    if (dir == null || !await dir.exists()) {
      return const PosterDiskCacheStats();
    }
    var count = 0;
    var bytes = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (_isTempFileName(p.basename(entity.path))) continue;
        try {
          final stat = await entity.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          count++;
          bytes += stat.size;
        } catch (_) {}
      }
    } catch (_) {}
    return PosterDiskCacheStats(fileCount: count, totalBytes: bytes);
  }

  /// 清空全部海报磁盘缓存。
  Future<int> clear() async {
    final dir = await _resolveDirectory();
    if (dir == null || !await dir.exists()) return 0;
    var deleted = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          final type =
              await FileSystemEntity.type(entity.path, followLinks: false);
          if (type == FileSystemEntityType.file ||
              type == FileSystemEntityType.link) {
            await entity.delete();
            deleted++;
          } else if (type == FileSystemEntityType.directory) {
            await entity.delete(recursive: true);
          }
        } catch (_) {}
      }
    } catch (_) {}
    return deleted;
  }

  /// 按保留天数与容量上限（MB）执行两步清理：
  /// 1. 先删超过 [retentionDays] 天的过期图片（`0` 表示不按天数清理）；
  /// 2. 若剩余总体积仍超过 [maxSizeMb] MB（`0` 表示不限容量），
  ///    按 `lastModified` 从老到新逐张淘汰，直到总体积回落至上限的 90%。
  Future<PosterCachePruneResult> prune({
    required int retentionDays,
    required int maxSizeMb,
  }) =>
      pruneWithByteLimit(
        retentionDays: retentionDays,
        maxSizeBytes: maxSizeMb <= 0 ? 0 : maxSizeMb * 1024 * 1024,
      );

  /// 字节级容量上限清理（便于单元测试精确验证 90% 水位线 LRU 淘汰）。
  @visibleForTesting
  Future<PosterCachePruneResult> pruneWithByteLimit({
    required int retentionDays,
    required int maxSizeBytes,
  }) async {
    final dir = await _resolveDirectory();
    if (dir == null || !await dir.exists()) {
      return const PosterCachePruneResult();
    }

    final now = _clock();
    final entries = <_CachedPosterEntry>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        try {
          final stat = await entity.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          if (_isTempFileName(name)) {
            if (now.difference(stat.modified) > const Duration(hours: 1)) {
              try {
                await File(entity.path).delete();
              } catch (_) {}
            }
            continue;
          }
          entries.add(_CachedPosterEntry(
            file: File(entity.path),
            size: stat.size,
            modified: stat.modified,
          ));
        } catch (_) {}
      }
    } catch (_) {
      return const PosterCachePruneResult();
    }

    var expiredDeleted = 0;
    var lruDeleted = 0;
    var bytesFreed = 0;
    final remaining = <_CachedPosterEntry>[];

    // 第 1 步：清理超过保留天数的过期图片
    if (retentionDays > 0) {
      final cutoff = now.subtract(Duration(days: retentionDays));
      for (final entry in entries) {
        if (entry.modified.isBefore(cutoff)) {
          try {
            await entry.file.delete();
            expiredDeleted++;
            bytesFreed += entry.size;
            continue;
          } catch (_) {}
        }
        remaining.add(entry);
      }
    } else {
      remaining.addAll(entries);
    }

    // 第 2 步：超限时按 lastModified 从老到新逐张淘汰至上限的 90%
    var totalBytes = remaining.fold<int>(0, (sum, entry) => sum + entry.size);
    if (maxSizeBytes > 0 && totalBytes > maxSizeBytes) {
      final targetBytes = (maxSizeBytes * lruTargetRatio).floor();
      remaining.sort((a, b) {
        final cmp = a.modified.compareTo(b.modified);
        return cmp != 0 ? cmp : a.file.path.compareTo(b.file.path);
      });
      var index = 0;
      while (index < remaining.length && totalBytes > targetBytes) {
        final entry = remaining[index];
        try {
          await entry.file.delete();
          totalBytes -= entry.size;
          lruDeleted++;
          bytesFreed += entry.size;
          remaining.removeAt(index);
          continue;
        } catch (_) {}
        index++;
      }
    }

    return PosterCachePruneResult(
      expiredDeleted: expiredDeleted,
      lruDeleted: lruDeleted,
      bytesFreed: bytesFreed,
      remainingFiles: remaining.length,
      remainingBytes: totalBytes,
    );
  }
}

class _CachedPosterEntry {
  final File file;
  final int size;
  final DateTime modified;

  const _CachedPosterEntry({
    required this.file,
    required this.size,
    required this.modified,
  });
}
