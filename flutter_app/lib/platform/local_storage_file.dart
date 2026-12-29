import 'dart:convert';
import 'dart:io';

import 'local_storage.dart';

/// 原生端文件持久化层（P1 修复：此前原生端全内存，关应用即丢）。
///
/// 无新依赖、只用 dart:io：全部 `linverse.*` 键（与原站/Web 版同名）
/// 存一份 JSON 文件（Map<String, String>），同步接口同步落盘：
/// 构造时同步加载，每次写/删同步原子落盘（同目录临时文件 + rename），
/// 损坏文件容错为空并把坏文件改名留底，不挡启动。
/// 会话、收藏、最近阅读、站点门缓存、设置本地数据共用同一实例
/// （[sharedFileLocalStorage]），键名与原站一致不变。
///
/// 存储目录选择（无 path_provider 时各候选的真实行为）：
/// - `Directory.current`：Android/iOS 上通常是 `/`，不可写或不可靠；
///   桌面端是启动时的工作目录，随启动方式漂移、可能只读、还会污染
///   用户目录。不用。
/// - `HOME` 环境变量：iOS 是应用沙盒容器根目录，macOS 沙盒下是容器
///   Data 目录、非沙盒是真实家目录——其下 `Library/Application Support`
///   是系统认可的应用数据位置，不会被系统清理、随备份保留；
///   Linux 是真实家目录（走 XDG 数据目录）；Windows 通常无 HOME，
///   用 `APPDATA`；Android 上 HOME 不可靠（可能未设或为 `/`），
///   仅当它明确指向 `/data/` 下（应用数据目录）且探活可写时才用。
/// - `Directory.systemTemp`：Android 是应用 cache 目录、iOS 是沙盒
///   tmp、macOS 是 `$TMPDIR`、Linux 多为 `/tmp`。关应用/重启进程
///   数据都在，但可能被系统在存储压力下清理，用户手动「清除缓存」
///   也会没。所以只作兜底（Android 无 HOME 可用时它是唯一选择）。
///
/// 残留：Android 要进真正的应用支持目录（files 目录、不被清缓存），
/// 仍需 path_provider 的 getApplicationSupportDirectory，或自写
/// 平台通道问原生层要路径——两者都不在本线文件所有权内，未擅自加。
/// 在那之前 Android 数据保留性 = cache 目录级别：日常关应用不丢，
/// 清缓存/系统存储压力清理会丢（会话丢了走原站重新认领流程）。

/// 候选目录（按优先序，纯函数便于测试；[resolveLocalStorageDirectory]
/// 逐个探活可写后取第一个）。
List<String> localStorageDirectoryCandidates({
  Map<String, String>? environment,
  String? operatingSystem,
  String? systemTempPath,
}) {
  final env = environment ?? Platform.environment;
  final os = operatingSystem ?? Platform.operatingSystem;
  final temp = systemTempPath ?? Directory.systemTemp.path;
  final sep = os == 'windows' ? r'\' : '/';
  String join(List<String> parts) => parts.where((p) => p.isNotEmpty).join(sep);

  final candidates = <String>[];
  // 显式覆盖（桌面调试/测试/便携运行）：给了就最优先。
  final override = env['LINVERSE_DATA_DIR'];
  if (override != null && override.isNotEmpty) candidates.add(override);

  final home = env['HOME'];
  final hasHome = home != null && home.isNotEmpty && home != '/';
  switch (os) {
    case 'android':
      // HOME 明确指向应用数据目录时优先（持久、不被清缓存）；
      // 否则落 cache 目录（systemTemp），探活不过再说。
      if (hasHome && home.startsWith('/data/')) {
        candidates.add(join([home, 'linverse']));
      }
      candidates.add(join([temp, 'linverse']));
    case 'ios':
    case 'macos':
      if (hasHome) {
        candidates.add(
          join([home, 'Library', 'Application Support', 'Linverse']),
        );
      }
      candidates.add(join([temp, 'Linverse']));
    case 'windows':
      final appData = env['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        candidates.add(join([appData, 'Linverse']));
      } else {
        final profile = env['USERPROFILE'];
        if (profile != null && profile.isNotEmpty) {
          candidates.add(join([profile, 'AppData', 'Roaming', 'Linverse']));
        }
      }
      candidates.add(join([temp, 'Linverse']));
    case 'linux':
      final xdg = env['XDG_DATA_HOME'];
      if (xdg != null && xdg.isNotEmpty) {
        candidates.add(join([xdg, 'linverse']));
      } else if (hasHome) {
        candidates.add(join([home, '.local', 'share', 'linverse']));
      }
      candidates.add(join([temp, 'linverse']));
    default:
      if (hasHome) candidates.add(join([home, '.linverse']));
      candidates.add(join([temp, 'linverse']));
  }
  return candidates;
}

/// 选第一个能建目录且探活可写的候选；全不可写时退回最后一个候选
/// （写入失败会被 [FileLocalStorage] 吞掉，内存态仍可用，不挡界面）。
Directory resolveLocalStorageDirectory({
  Map<String, String>? environment,
  String? operatingSystem,
  String? systemTempPath,
}) {
  final candidates = localStorageDirectoryCandidates(
    environment: environment,
    operatingSystem: operatingSystem,
    systemTempPath: systemTempPath,
  );
  for (final path in candidates) {
    final dir = Directory(path);
    try {
      dir.createSync(recursive: true);
      final probe = File(
        '${dir.path}${Platform.pathSeparator}'
        '.linverse-write-probe',
      );
      probe.writeAsStringSync('ok', flush: true);
      probe.deleteSync();
      return dir;
    } catch (_) {
      // 不可写就试下一个候选。
    }
  }
  return Directory(candidates.last);
}

/// JSON 文件版 [LocalStorage]：同步加载、同步原子落盘、损坏容错。
class FileLocalStorage implements LocalStorage {
  FileLocalStorage(
    Directory directory, {
    String fileName = 'linverse-local-storage.json',
  }) : _file = File('${directory.path}${Platform.pathSeparator}$fileName') {
    _values = _load();
    _signature = _fileSignature();
  }

  final File _file;
  Map<String, String> _values = {};
  String _signature = '';

  /// 数据文件路径（诊断/测试用）。
  String get filePath => _file.path;

  @override
  String? read(String key) {
    _reloadIfChanged();
    return _values[key];
  }

  @override
  void write(String key, String value) {
    _reloadIfChanged();
    _values[key] = value;
    _persist();
  }

  @override
  void remove(String key) {
    _reloadIfChanged();
    if (_values.remove(key) != null) _persist();
  }

  @override
  List<String> get keys {
    _reloadIfChanged();
    return _values.keys.toList();
  }

  String _fileSignature() {
    try {
      final stat = _file.statSync();
      if (stat.type == FileSystemEntityType.notFound) return '';
      return '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
    } catch (_) {
      return '';
    }
  }

  /// 另一个实例（或进程）写过同一文件时，读/写前先同步回来，
  /// 避免整表覆盖把别人的键冲掉。应用内走单例，正常不会触发。
  void _reloadIfChanged() {
    final signature = _fileSignature();
    if (signature == _signature) return;
    _values = _load();
    _signature = signature;
  }

  Map<String, String> _load() {
    try {
      if (!_file.existsSync()) return {};
      final decoded = jsonDecode(_file.readAsStringSync());
      if (decoded is! Map) {
        _quarantineCorrupt();
        return {};
      }
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } catch (_) {
      // JSON 损坏/读不了：按空存储启动（原站 localStorage 读失败
      // 同款吞掉），坏文件改名留底，下一次写重新建干净文件。
      _quarantineCorrupt();
      return {};
    }
  }

  void _quarantineCorrupt() {
    try {
      if (!_file.existsSync()) return;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      _file.renameSync('${_file.path}.corrupt-$stamp');
    } catch (_) {
      // 留底失败就算了，容错优先。
    }
  }

  void _persist() {
    try {
      _file.parent.createSync(recursive: true);
      // 原子写：同目录临时文件写满刷盘后 rename 覆盖，写一半被杀
      // 也只会留下临时文件，原文件完好。
      final tmp = File('${_file.path}.tmp.$pid');
      tmp.writeAsStringSync(jsonEncode(_values), flush: true);
      try {
        tmp.renameSync(_file.path);
      } on FileSystemException {
        // 个别平台（Windows）rename 不覆盖已存在目标：删旧再改名。
        if (_file.existsSync()) _file.deleteSync();
        tmp.renameSync(_file.path);
      }
      _signature = _fileSignature();
    } catch (_) {
      // 与 Web 版同款：存不下静默，内存态保留，不挡界面。
      // _signature 不更新，下次读不会误判文件已变而冲掉内存态。
    }
  }
}

LocalStorage? _shared;

/// 全应用共用一份文件存储（会话/收藏/最近阅读/站点门/设置同表，
/// 与原站共用同一批 localStorage 键的形态一致）。
LocalStorage sharedFileLocalStorage() =>
    _shared ??= FileLocalStorage(resolveLocalStorageDirectory());
