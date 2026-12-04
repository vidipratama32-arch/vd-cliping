import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import 'exporter.dart';
import 'models.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0B0A10),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const VDClipingApp());
}

// ============================================================================
// THEME & CONSTANTS (DARK MODE + MODERN PURPLE ACCENT)
// ============================================================================

class VDColors {
  static const Color bgPrimary = Color(0xFF0B0A10);
  static const Color bgSecondary = Color(0xFF13111C);
  static const Color bgCard = Color(0xFF1B1828);
  static const Color bgElevated = Color(0xFF242035);
  static const Color purplePrimary = Color(0xFF8B5CF6);
  static const Color purpleBright = Color(0xFFA855F7);
  static const Color purpleSoft = Color(0xFF3B2866);
  static const Color cyanAccent = Color(0xFF22D3EE);
  static const Color emeraldAccent = Color(0xFF10B981);
  static const Color amberAccent = Color(0xFFF59E0B);
  static const Color textPrimary = Color(0xFFF8FAFC);
  static const Color textSecondary = Color(0xFF94A3B8);
  static const Color textMuted = Color(0xFF64748B);
  static const Color borderSubtle = Color(0xFF2C2740);
}

enum YouTubeLinkType {
  watch,
  shortUrl,
  live,
  shorts,
  invalid,
}

class YouTubeValidationResult {
  final bool isValid;
  final YouTubeLinkType type;
  final String? videoId;
  final String message;

  const YouTubeValidationResult({
    required this.isValid,
    required this.type,
    this.videoId,
    required this.message,
  });
}

YouTubeValidationResult validateYouTubeUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    return const YouTubeValidationResult(
      isValid: false,
      type: YouTubeLinkType.invalid,
      message: 'Masukkan tautan YouTube atau unggah file MP4 dari penyimpanan internal.',
    );
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (!uri.isScheme('http') && !uri.isScheme('https'))) {
    return const YouTubeValidationResult(
      isValid: false,
      type: YouTubeLinkType.invalid,
      message: 'Format tautan tidak valid. Gunakan format URL http:// atau https://.',
    );
  }

  final host = uri.host
      .toLowerCase()
      .replaceFirst('www.', '')
      .replaceFirst('m.', '');
  if (host != 'youtube.com' && host != 'youtu.be') {
    return const YouTubeValidationResult(
      isValid: false,
      type: YouTubeLinkType.invalid,
      message:
          'Tautan bukan dari YouTube. Silakan unggah file MP4 langsung dari penyimpanan internal HP.',
    );
  }

  String? videoId;
  YouTubeLinkType type = YouTubeLinkType.invalid;

  if (host == 'youtu.be') {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isNotEmpty) {
      videoId = segments.first;
      type = YouTubeLinkType.shortUrl;
    }
  } else if (host == 'youtube.com') {
    if (uri.path == '/watch' &&
        uri.queryParameters['v'] != null &&
        uri.queryParameters['v']!.isNotEmpty) {
      videoId = uri.queryParameters['v'];
      type = YouTubeLinkType.watch;
    } else if (uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == 'shorts' &&
        uri.pathSegments.length >= 2) {
      videoId = uri.pathSegments[1];
      type = YouTubeLinkType.shorts;
    } else if (uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == 'live' &&
        uri.pathSegments.length >= 2) {
      videoId = uri.pathSegments[1];
      type = YouTubeLinkType.live;
    } else if (uri.queryParameters['v'] != null &&
        uri.queryParameters['v']!.isNotEmpty) {
      videoId = uri.queryParameters['v'];
      type = YouTubeLinkType.watch;
    }
  }

  if (videoId == null || videoId.length < 6) {
    return const YouTubeValidationResult(
      isValid: false,
      type: YouTubeLinkType.invalid,
      message:
          'ID video tidak dapat dibaca atau tautan tidak dapat diakses. Silakan unggah file MP4 lokal.',
    );
  }

  final typeLabel = switch (type) {
    YouTubeLinkType.watch => 'YouTube Watch',
    YouTubeLinkType.shortUrl => 'YouTube Short Link (youtu.be)',
    YouTubeLinkType.live => 'YouTube Live',
    YouTubeLinkType.shorts => 'YouTube Shorts',
    YouTubeLinkType.invalid => 'Tidak Valid',
  };

  return YouTubeValidationResult(
    isValid: true,
    type: type,
    videoId: videoId,
    message:
        'Terdeteksi $typeLabel (ID: $videoId). Aplikasi tidak mengunduh dari YouTube; unggah file MP4 milik Anda untuk diproses.',
  );
}

// ============================================================================
// STORAGE MANAGER & FFMPEG PIPELINE BUILDER
// ============================================================================

class StorageManager {
  static const String targetRelativePath = 'VD Cliping/VDI Konten';

  static Future<Directory> ensureOutputDirectory({bool ask = false}) async {
    if (Platform.isAndroid) {
      if (ask) {
        // Android 11+: "Akses semua file". Android 10 ke bawah: izin storage.
        final all = await Permission.manageExternalStorage.request();
        if (!all.isGranted) await Permission.storage.request();
      }
      try {
        final dir = Directory('/storage/emulated/0/$targetRelativePath');
        await dir.create(recursive: true);
        final probe = File('${dir.path}/.tes');
        await probe.writeAsString('ok', flush: true);
        await probe.delete();
        return dir;
      } on FileSystemException {
        // Izin ditolak: pakai folder milik aplikasi.
      }
    }
    final base = (Platform.isAndroid ? await getExternalStorageDirectory() : null) ??
        await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, targetRelativePath));
    await dir.create(recursive: true);
    return dir;
  }

  static String buildUniqueMp4FileName(int index, String clipTitle) {
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}_'
        '${now.millisecond.toString().padLeft(3, '0')}';
    final sanitized = clipTitle
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final safeName = sanitized.isEmpty ? 'klip' : sanitized;
    return 'VDI_${index + 1}_${safeName}_$stamp.mp4';
  }
}

// ============================================================================
// ROOT APP
// ============================================================================

class VDClipingApp extends StatelessWidget {
  const VDClipingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VD Cliping',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: VDColors.bgPrimary,
        colorScheme: const ColorScheme.dark(
          primary: VDColors.purplePrimary,
          secondary: VDColors.cyanAccent,
          surface: VDColors.bgCard,
          onPrimary: Colors.white,
          onSurface: VDColors.textPrimary,
        ),
        fontFamily: 'Roboto',
        cardTheme: CardThemeData(
          color: VDColors.bgCard,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: VDColors.borderSubtle),
          ),
        ),
      ),
      home: const VDClipingHomeScreen(),
    );
  }
}

// ============================================================================
// MAIN WORKSPACE SCREEN
// ============================================================================

class VDClipingHomeScreen extends StatefulWidget {
  const VDClipingHomeScreen({super.key});

  @override
  State<VDClipingHomeScreen> createState() => _VDClipingHomeScreenState();
}

class _VDClipingHomeScreenState extends State<VDClipingHomeScreen> {
  int _navIndex = 0;

  final TextEditingController _ytUrlController = TextEditingController();
  YouTubeValidationResult? _ytValidation;
  String? _localVideoPath;
  String _sourceLabel = 'Belum ada video dipilih (Unggah MP4 lokal atau cek link YouTube)';
  double _sourceDurationSec = 120.0;
  VideoPlayerController? _videoController;
  bool _isVideoInitialized = false;
  bool _isPlaying = false;
  double _playheadSec = 0.0;
  Timer? _simulatedPlayTimer;
  final ClipExporter _exporter = ClipExporter();
  String _outputPath = 'Internal Storage/VD Cliping/VDI Konten/';

  final List<ClipItem> _clips = [];
  int _activeClipIndex = 0;
  int _desiredClipCount = 3;
  final TextEditingController _customClipCountController =
      TextEditingController(text: '3');

  int _editorToolIndex = 0;

  final OutputSettings _outputSettings = OutputSettings();
  bool _isExporting = false;
  double _exportProgress = 0.0;
  String _exportStatusText = '';
  Duration _estimatedRemaining = Duration.zero;
  final List<ExportedVideoRecord> _exportedRecords = [];

  @override
  void initState() {
    super.initState();
    _initDefaultClips(3);
    _refreshExportedFolder();
  }

  @override
  void dispose() {
    _ytUrlController.dispose();
    _customClipCountController.dispose();
    _simulatedPlayTimer?.cancel();
    _videoController?.dispose();
    super.dispose();
  }

  ClipItem get _activeClip {
    if (_clips.isEmpty) {
      _clips.add(ClipItem(id: 'clip_default', title: 'Klip 1', startSec: 0, endSec: 15));
    }
    _activeClipIndex = _activeClipIndex.clamp(0, _clips.length - 1);
    return _clips[_activeClipIndex];
  }

  void _initDefaultClips(int count) {
    final safeCount = count.clamp(1, 50);
    final segmentLen = _sourceDurationSec / safeCount;
    _clips.clear();
    for (int i = 0; i < safeCount; i++) {
      final start = i * segmentLen;
      final end = math.min((i + 1) * segmentLen, _sourceDurationSec);
      _clips.add(
        ClipItem(
          id: 'clip_${DateTime.now().millisecondsSinceEpoch}_$i',
          title: 'Klip ${i + 1}',
          startSec: double.parse(start.toStringAsFixed(1)),
          endSec: double.parse(end.toStringAsFixed(1)),
          isSelected: i == 0,
        ),
      );
    }
    _activeClipIndex = 0;
    _desiredClipCount = safeCount;
    _customClipCountController.text = '$safeCount';
    _playheadSec = _clips.first.startSec;
    if (mounted) setState(() {});
  }

  void _addNewClip() {
    final idx = _clips.length;
    final lastEnd = _clips.isNotEmpty ? _clips.last.endSec : 0.0;
    final start = lastEnd >= _sourceDurationSec - 2.0 ? 0.0 : lastEnd;
    final end = math.min(start + 15.0, _sourceDurationSec);
    final newClip = ClipItem(
      id: 'clip_${DateTime.now().millisecondsSinceEpoch}_$idx',
      title: 'Klip ${idx + 1}',
      startSec: double.parse(start.toStringAsFixed(1)),
      endSec: double.parse(end.toStringAsFixed(1)),
    );
    setState(() {
      _clips.add(newClip);
      _activeClipIndex = _clips.length - 1;
      _desiredClipCount = _clips.length;
      _customClipCountController.text = '${_clips.length}';
      _playheadSec = newClip.startSec;
    });
  }

  void _deleteClip(int index) {
    if (_clips.length <= 1) {
      _showSnack('Minimal harus ada 1 klip aktif di timeline.');
      return;
    }
    setState(() {
      _clips.removeAt(index);
      _activeClipIndex = _activeClipIndex.clamp(0, _clips.length - 1);
      _desiredClipCount = _clips.length;
      _customClipCountController.text = '${_clips.length}';
    });
  }

  void _mergeSelectedClips() {
    final selectedIndices = <int>[];
    for (int i = 0; i < _clips.length; i++) {
      if (_clips[i].isSelected) selectedIndices.add(i);
    }
    if (selectedIndices.length < 2) {
      _showSnack('Centang minimal 2 klip untuk menggabungkannya.');
      return;
    }

    selectedIndices.sort();
    final first = _clips[selectedIndices.first];
    double minStart = first.startSec;
    double maxEnd = first.endSec;
    final mergedCaptions = <CaptionSegment>[];

    for (final idx in selectedIndices) {
      final c = _clips[idx];
      if (c.startSec < minStart) minStart = c.startSec;
      if (c.endSec > maxEnd) maxEnd = c.endSec;
      mergedCaptions.addAll(c.captions.map((cap) => CaptionSegment(
            id: cap.id,
            startSec: cap.startSec + c.startSec,
            endSec: cap.endSec + c.startSec,
            text: cap.text,
            animationStyle: cap.animationStyle,
            textColor: cap.textColor,
            bgColor: cap.bgColor,
          )));
    }

    for (final cap in mergedCaptions) {
      cap.startSec -= minStart;
      cap.endSec -= minStart;
    }

    final mergedClip = first.copyWith(
      id: 'merged_${DateTime.now().millisecondsSinceEpoch}',
      title: 'Gabungan (${selectedIndices.length} Klip)',
      startSec: minStart,
      endSec: maxEnd,
      captions: mergedCaptions,
      isSelected: false,
    );

    setState(() {
      for (final idx in selectedIndices.reversed) {
        _clips.removeAt(idx);
      }
      _clips.insert(selectedIndices.first.clamp(0, _clips.length), mergedClip);
      _activeClipIndex = selectedIndices.first.clamp(0, _clips.length - 1);
      _desiredClipCount = _clips.length;
      _customClipCountController.text = '${_clips.length}';
    });
    _showSnack('Berhasil menggabungkan ${selectedIndices.length} klip.');
  }

  void _onValidateYouTube() {
    final result = validateYouTubeUrl(_ytUrlController.text);
    setState(() {
      _ytValidation = result;
    });
  }

  Future<void> _pickLocalVideoFromDevice() async {
    if (_isExporting) return;
    try {
      final picked = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (picked == null) return;
      await _loadLocalVideoPath(picked.path);
    } catch (e) {
      _showSnack('Gagal membuka pemilih video: $e');
    }
  }

  Future<void> _loadLocalVideoPath(String path) async {
    if (path.isEmpty) return;
    _simulatedPlayTimer?.cancel();
    final old = _videoController;
    setState(() {
      _videoController = null;
      _isVideoInitialized = false;
      _isPlaying = false;
    });
    await old?.dispose();

    final controller = VideoPlayerController.file(File(path));
    try {
      await controller.initialize();
      final durSec = controller.value.duration.inMilliseconds / 1000.0;
      if (durSec < 1.0) throw Exception('durasi video kurang dari 1 detik');
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _localVideoPath = path;
        _videoController = controller;
        _isVideoInitialized = true;
        _sourceLabel = p.basename(path);
        _sourceDurationSec = durSec;
      });
      _initDefaultClips(_desiredClipCount);
      _showSnack('Video dimuat: ${p.basename(path)}');
    } catch (e) {
      await controller.dispose();
      if (!mounted) return;
      setState(() {
        _localVideoPath = null;
        _sourceLabel = 'Belum ada video dipilih';
      });
      _showSnack('Video tidak bisa dibuka: $e');
    }
  }

  void _togglePlay() {
    if (_isPlaying) {
      _pausePreview();
    } else {
      _startPreview();
    }
  }

  void _startPreview() {
    final clip = _activeClip;
    if (_playheadSec < clip.startSec || _playheadSec >= clip.endSec) {
      _playheadSec = clip.startSec;
    }
    setState(() => _isPlaying = true);

    if (_isVideoInitialized && _videoController != null) {
      _videoController!.seekTo(Duration(milliseconds: (_playheadSec * 1000).round()));
      _videoController!.setVolume(clip.volume.clamp(0.0, 1.0));
      _videoController!.play();
    }

    _simulatedPlayTimer?.cancel();
    _simulatedPlayTimer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        final c = _videoController;
        _playheadSec = c != null && c.value.isPlaying
            ? c.value.position.inMilliseconds / 1000.0
            : _playheadSec + 0.1;
        if (_playheadSec >= _activeClip.endSec) {
          _playheadSec = _activeClip.startSec;
          if (_isVideoInitialized && _videoController != null) {
            _videoController!
                .seekTo(Duration(milliseconds: (_playheadSec * 1000).round()));
            _videoController!.play();
          }
        }
      });
    });
  }

  void _pausePreview() {
    _simulatedPlayTimer?.cancel();
    if (_isVideoInitialized && _videoController != null) {
      _videoController!.pause();
    }
    setState(() => _isPlaying = false);
  }

  void _stopPreview() {
    _simulatedPlayTimer?.cancel();
    if (_isVideoInitialized && _videoController != null) {
      _videoController!.pause();
      _videoController!
          .seekTo(Duration(milliseconds: (_activeClip.startSec * 1000).round()));
    }
    setState(() {
      _isPlaying = false;
      _playheadSec = _activeClip.startSec;
    });
  }

  void _seekTo(double sec) {
    final clamped = sec.clamp(0.0, _sourceDurationSec);
    setState(() => _playheadSec = clamped);
    if (_isVideoInitialized && _videoController != null) {
      _videoController!.seekTo(Duration(milliseconds: (clamped * 1000).round()));
    }
  }

  Future<void> _refreshExportedFolder() async {
    try {
      final dir = await StorageManager.ensureOutputDirectory();
      _outputPath = dir.path;
      final entries = await dir.list().toList();
      final mp4Files = entries
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.mp4'))
          .toList();
      mp4Files.sort(
          (a, b) => b.statSync().modified.compareTo(a.statSync().modified));

      final records = <ExportedVideoRecord>[];
      for (final file in mp4Files) {
        final stat = await file.stat();
        records.add(
          ExportedVideoRecord(
            filePath: file.path,
            fileName: p.basename(file.path),
            exportedAt: stat.modified,
            fileSizeBytes: stat.size,
          ),
        );
      }
      if (mounted) {
        setState(() {
          _exportedRecords
            ..clear()
            ..addAll(records);
        });
      }
    } catch (e) {
      debugPrint('Refresh folder error: $e');
    }
  }

  Future<void> _exportClips({required bool exportAll}) async {
    if (_isExporting) return;
    final source = _localVideoPath;
    if (source == null || !await File(source).exists()) {
      _showSnack('Pilih video dari HP terlebih dahulu (Upload MP4).');
      return;
    }
    // Salinan, agar suntingan selama export tidak mengubah hasil.
    final targets = (exportAll ? _clips : [_activeClip]).map((c) => c.copyWith()).toList();
    _pausePreview();
    setState(() {
      _isExporting = true;
      _exportProgress = 0.0;
      _estimatedRemaining = Duration.zero;
      _exportStatusText = 'Menyiapkan export...';
    });
    _exporter.reset();

    var done = 0;
    try {
      final outDir = await StorageManager.ensureOutputDirectory(ask: true);
      final started = DateTime.now();
      for (int i = 0; i < targets.length; i++) {
        final clip = targets[i];
        final outPath =
            p.join(outDir.path, StorageManager.buildUniqueMp4FileName(i, clip.title));
        await _exporter.export(
          inputPath: source,
          outputPath: outPath,
          clip: clip,
          settings: _outputSettings,
          onProgress: (fraction) {
            if (!mounted) return;
            final overall = (i + fraction) / targets.length;
            final ms = DateTime.now().difference(started).inMilliseconds;
            setState(() {
              _exportProgress = overall;
              _estimatedRemaining = Duration(
                  milliseconds: overall > 0.02 ? (ms / overall - ms).round() : 0);
              _exportStatusText =
                  'Memproses ${clip.title} (${i + 1}/${targets.length}) • ${(overall * 100).round()}%';
            });
          },
        );
        done++;
      }
      await _refreshExportedFolder();
      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _navIndex = 2;
        _outputPath = outDir.path;
      });
      _showSnack('$done video tersimpan di ${outDir.path}');
    } catch (e) {
      await _refreshExportedFolder();
      if (!mounted) return;
      setState(() => _isExporting = false);
      _showSnack(e is ExportCancelled
          ? 'Export dibatalkan ($done klip selesai).'
          : 'Export gagal: $e');
    }
  }

  Future<void> _shareVideo(ExportedVideoRecord record,
      {String? platformHint}) async {
    final file = File(record.filePath);
    if (!await file.exists()) {
      _showSnack('File tidak ditemukan di penyimpanan.');
      return;
    }
    await SharePlus.instance.share(ShareParams(
      files: [XFile(record.filePath)],
      text: platformHint != null
          ? 'Dibuat dengan VD Cliping untuk $platformHint — ${record.fileName}'
          : 'Dibuat dengan VD Cliping — ${record.fileName}',
    ));
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: VDColors.bgElevated,
        behavior: SnackBarBehavior.floating,
        content: Text(msg, style: const TextStyle(color: VDColors.textPrimary)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: VDColors.bgPrimary,
      appBar: _buildTopBar(),
      body: _buildBody(),
      bottomNavigationBar: _buildBottomNav(),
    );
  }

  PreferredSizeWidget _buildTopBar() {
    return AppBar(
      backgroundColor: VDColors.bgSecondary,
      elevation: 0,
      titleSpacing: 16,
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [VDColors.purplePrimary, VDColors.purpleBright],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.auto_awesome_motion_rounded,
                color: Colors.white, size: 20),
          ),
          const SizedBox(width: 10),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'VD Cliping',
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: 0.2),
              ),
              Text(
                'Clipper & Editor Video • Gratis',
                style: TextStyle(fontSize: 11, color: VDColors.purpleBright),
              ),
            ],
          ),
        ],
      ),
      actions: [
        Container(
          margin: const EdgeInsets.only(right: 12),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: VDColors.purpleSoft.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(20),
            border:
                Border.all(color: VDColors.purplePrimary.withValues(alpha: 0.5)),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.verified_rounded, size: 14, color: VDColors.cyanAccent),
              SizedBox(width: 4),
              Text('No Watermark',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBody() {
    if (_navIndex == 2) return _buildFolderTab();
    if (_navIndex == 1) return _buildMultiClipAndExportTab();
    return _buildStudioEditTab();
  }

  Widget _buildStudioEditTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        _buildSourceInputCard(),
        const SizedBox(height: 12),
        _buildRealTimePreviewCard(),
        const SizedBox(height: 12),
        _buildMultiClipTimelineCard(),
        const SizedBox(height: 12),
        _buildProEditorToolsCard(),
      ],
    );
  }

  Widget _buildSourceInputCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.link_rounded,
                    color: VDColors.purpleBright, size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '1. Input Video (YouTube / MP4 Internal)',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                ),
                TextButton.icon(
                  onPressed: _pickLocalVideoFromDevice,
                  icon: const Icon(Icons.folder_open_rounded, size: 16),
                  label: const Text('Upload MP4', style: TextStyle(fontSize: 12)),
                  style: TextButton.styleFrom(
                    foregroundColor: VDColors.cyanAccent,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ytUrlController,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText:
                          'Tempel link YouTube (watch, youtu.be, live, shorts)...',
                      hintStyle: const TextStyle(
                          color: VDColors.textMuted, fontSize: 12),
                      filled: true,
                      fillColor: VDColors.bgSecondary,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 11),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide:
                            const BorderSide(color: VDColors.borderSubtle),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide:
                            const BorderSide(color: VDColors.borderSubtle),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide:
                            const BorderSide(color: VDColors.purplePrimary),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _onValidateYouTube,
                  style: FilledButton.styleFrom(
                    backgroundColor: VDColors.purplePrimary,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Cek Link',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            if (_ytValidation != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _ytValidation!.isValid
                      ? VDColors.emeraldAccent.withValues(alpha: 0.12)
                      : VDColors.amberAccent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _ytValidation!.isValid
                        ? VDColors.emeraldAccent.withValues(alpha: 0.4)
                        : VDColors.amberAccent.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _ytValidation!.isValid
                          ? Icons.check_circle_rounded
                          : Icons.warning_amber_rounded,
                      size: 16,
                      color: _ytValidation!.isValid
                          ? VDColors.emeraldAccent
                          : VDColors.amberAccent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _ytValidation!.message,
                            style: const TextStyle(fontSize: 12),
                          ),
                          const SizedBox(height: 6),
                          InkWell(
                            onTap: _pickLocalVideoFromDevice,
                            child: const Text(
                              '→ Pilih file MP4 dari penyimpanan internal HP',
                              style: TextStyle(
                                fontSize: 12,
                                color: VDColors.cyanAccent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.movie_creation_outlined,
                    size: 14, color: VDColors.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Sumber aktif: $_sourceLabel (${_sourceDurationSec.toStringAsFixed(0)}s)',
                    style: const TextStyle(
                        fontSize: 11, color: VDColors.textSecondary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRealTimePreviewCard() {
    final clip = _activeClip;
    final relSec = (_playheadSec - clip.startSec).clamp(0.0, clip.durationSec);
    final activeCaptions = clip.captions
        .where((c) => relSec >= c.startSec && relSec <= c.endSec)
        .toList();

    final ratio = switch (_outputSettings.aspectRatio) {
      '16:9' => 16 / 9,
      '1:1' => 1.0,
      '4:5' => 4 / 5,
      _ => 9 / 16,
    };

    final motionPhase = (relSec * 1.4) % (2 * math.pi);
    final dx = clip.motionPreset == 'Smooth Pan'
        ? math.sin(motionPhase) * 10
        : (clip.motionPreset == 'Dynamic Shake'
            ? math.cos(motionPhase * 4) * 3
            : 0.0);
    final dy = clip.motionPreset == 'Ken Burns'
        ? math.sin(motionPhase * 0.5) * 6
        : 0.0;
    final dynamicZoom = clip.zoomScale +
        (clip.motionPreset == 'Ken Burns'
            ? 0.06 * math.sin(motionPhase * 0.5).abs()
            : 0.0);

    final filterOverlayColor = switch (clip.filterPreset) {
      'Cinematic Teal' => const Color(0x280EA5E9),
      'Warm Vintage' => const Color(0x28F59E0B),
      'Moody Violet' => const Color(0x2E8B5CF6),
      'Crisp HDR' => const Color(0x14FFFFFF),
      _ => Colors.transparent,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.play_circle_filled_rounded,
                    color: VDColors.purpleBright, size: 19),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Preview Real-Time • ${clip.title} (${_outputSettings.aspectRatio})',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: VDColors.bgElevated,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_playheadSec.toStringAsFixed(1)}s / ${clip.endSec.toStringAsFixed(1)}s',
                    style: const TextStyle(
                        fontSize: 11,
                        color: VDColors.cyanAccent,
                        fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              height: 280,
              decoration: BoxDecoration(
                color: const Color(0xFF07060B),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: VDColors.purplePrimary.withValues(alpha: 0.45)),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: ImageFiltered(
                        imageFilter: ColorFilter.mode(
                          Colors.black.withValues(
                              alpha: (0.25 + clip.backgroundBlur * 0.45)
                                  .clamp(0.0, 0.85)),
                          BlendMode.darken,
                        ),
                        child: Container(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                Color(0xFF2E1065),
                                Color(0xFF0F172A),
                                Color(0xFF3B0764)
                              ],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                        ),
                      ),
                    ),
                    AspectRatio(
                      aspectRatio: ratio.clamp(0.55, 1.85),
                      child: Transform.translate(
                        offset: Offset(dx, dy),
                        child: Transform.scale(
                          scale: dynamicZoom.clamp(0.8, 1.8),
                          child: ColorFiltered(
                            colorFilter: ColorFilter.mode(
                                filterOverlayColor, BlendMode.srcATop),
                            child: Container(
                              decoration: BoxDecoration(
                                color: VDColors.bgSecondary,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (_isVideoInitialized &&
                                      _videoController != null)
                                    FittedBox(
                                      fit: BoxFit.contain,
                                      child: SizedBox(
                                        width: _videoController!.value.size.width,
                                        height: _videoController!.value.size.height,
                                        child: VideoPlayer(_videoController!),
                                      ),
                                    )
                                  else
                                    _buildDynamicSceneCanvas(clip, relSec),
                                  Positioned(
                                    top: 8,
                                    left: 8,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 7, vertical: 3),
                                      decoration: BoxDecoration(
                                        color:
                                            Colors.black.withValues(alpha: 0.6),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '${clip.socialTemplate} • ${clip.filterPreset}',
                                        style: const TextStyle(
                                            fontSize: 10, color: Colors.white70),
                                      ),
                                    ),
                                  ),
                                  if (activeCaptions.isNotEmpty)
                                    Positioned(
                                      bottom: 16,
                                      left: 10,
                                      right: 10,
                                      child: Column(
                                        children: activeCaptions.map((cap) {
                                          final popScale = cap.animationStyle ==
                                                  'Pop Bounce'
                                              ? 1.0 +
                                                  0.08 *
                                                      math.sin(
                                                          ((relSec - cap.startSec) *
                                                                  6)
                                                              .clamp(
                                                                  0, math.pi))
                                              : 1.0;
                                          return Transform.scale(
                                            scale: popScale,
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 10,
                                                      vertical: 5),
                                              decoration: BoxDecoration(
                                                color: cap.bgColor,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              child: Text(
                                                cap.text,
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  color: cap.textColor,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: VDColors.purpleBright,
                inactiveTrackColor: VDColors.bgElevated,
                thumbColor: VDColors.purpleBright,
                overlayColor: VDColors.purplePrimary.withValues(alpha: 0.25),
                trackHeight: 4,
              ),
              child: Slider(
                min: 0.0,
                max: math.max(1.0, _sourceDurationSec),
                value: _playheadSec.clamp(0.0, math.max(1.0, _sourceDurationSec)),
                onChanged: _seekTo,
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    IconButton.filled(
                      onPressed: _togglePlay,
                      style: IconButton.styleFrom(
                          backgroundColor: VDColors.purplePrimary),
                      icon: Icon(_isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded),
                      tooltip: _isPlaying ? 'Pause' : 'Play',
                    ),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      onPressed: _stopPreview,
                      icon: const Icon(Icons.stop_rounded),
                      tooltip: 'Stop',
                    ),
                  ],
                ),
                DropdownButton<int>(
                  value: _activeClipIndex,
                  dropdownColor: VDColors.bgElevated,
                  underline: const SizedBox.shrink(),
                  items: List.generate(
                    _clips.length,
                    (i) => DropdownMenuItem(
                      value: i,
                      child: Text(
                        'Preview ${_clips[i].title} (${_clips[i].durationSec.toStringAsFixed(1)}s)',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  onChanged: (val) {
                    if (val == null) return;
                    setState(() {
                      _activeClipIndex = val;
                      _playheadSec = _clips[val].startSec;
                    });
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDynamicSceneCanvas(ClipItem clip, double relSec) {
    const barCount = 14;
    return Container(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.auto_awesome_rounded,
            color: VDColors.purpleBright.withValues(alpha: 0.85),
            size: 28,
          ),
          const SizedBox(height: 6),
          Text(
            clip.title,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Text(
            'Transisi: ${clip.transitionIn} • Zoom ${clip.zoomScale.toStringAsFixed(2)}x',
            style: const TextStyle(fontSize: 10, color: VDColors.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 24,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: List.generate(barCount, (idx) {
                final wave = ((math.sin(relSec * 5 + idx * 0.6) + 1) / 2);
                final h =
                    (6 + wave * 18) * (clip.volume.clamp(0.1, 1.5) / 1.2);
                return Container(
                  width: 4,
                  height: h.clamp(4, 24),
                  margin: const EdgeInsets.symmetric(horizontal: 1.5),
                  decoration: BoxDecoration(
                    color: clip.audioEnhance
                        ? VDColors.cyanAccent
                        : VDColors.purpleBright,
                    borderRadius: BorderRadius.circular(2),
                  ),
                );
              }),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMultiClipTimelineCard() {
    final clip = _activeClip;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.content_cut_rounded,
                    color: VDColors.purpleBright, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '2. Multi-Clipping & Timeline (${_clips.length} Klip)',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                ),
                IconButton(
                  onPressed: _addNewClip,
                  icon: const Icon(Icons.add_circle_outline_rounded,
                      color: VDColors.cyanAccent),
                  tooltip: 'Tambah Klip',
                ),
                IconButton(
                  onPressed: _mergeSelectedClips,
                  icon: const Icon(Icons.merge_type_rounded,
                      color: VDColors.purpleBright),
                  tooltip: 'Gabungkan Klip Tercinta/Terpilih',
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Auto-bagi:',
                    style:
                        TextStyle(fontSize: 12, color: VDColors.textSecondary)),
                for (final preset in [2, 5, 10, 20])
                  ChoiceChip(
                    label: Text('$preset Klip', style: const TextStyle(fontSize: 11)),
                    selected: _clips.length == preset,
                    selectedColor: VDColors.purplePrimary,
                    onSelected: (_) => _initDefaultClips(preset),
                  ),
                SizedBox(
                  width: 78,
                  child: TextField(
                    controller: _customClipCountController,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Custom',
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 7),
                      filled: true,
                      fillColor: VDColors.bgSecondary,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                    onSubmitted: (v) {
                      final parsed = int.tryParse(v.trim());
                      if (parsed != null && parsed > 0) {
                        _initDefaultClips(parsed);
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 62,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _clips.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final item = _clips[index];
                  final selected = index == _activeClipIndex;
                  return GestureDetector(
                    onTap: () {
                      setState(() {
                        _activeClipIndex = index;
                        _playheadSec = item.startSec;
                      });
                    },
                    child: Container(
                      width: (item.durationSec * 6.5).clamp(112.0, 220.0),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: selected
                            ? VDColors.purpleSoft
                            : VDColors.bgSecondary,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: selected
                              ? VDColors.purpleBright
                              : VDColors.borderSubtle,
                          width: selected ? 1.6 : 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: Checkbox(
                                  value: item.isSelected,
                                  activeColor: VDColors.purplePrimary,
                                  onChanged: (val) {
                                    setState(
                                        () => item.isSelected = val ?? false);
                                  },
                                ),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  item.title,
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              InkWell(
                                onTap: () => _deleteClip(index),
                                child: const Icon(Icons.close_rounded,
                                    size: 15, color: VDColors.textSecondary),
                              ),
                            ],
                          ),
                          Text(
                            '${item.startSec.toStringAsFixed(1)}s - ${item.endSec.toStringAsFixed(1)}s (${item.durationSec.toStringAsFixed(1)}s)',
                            style: const TextStyle(
                                fontSize: 10, color: VDColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Atur Awal & Akhir ${clip.title} (Durasi: ${clip.durationSec.toStringAsFixed(1)}s)',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            RangeSlider(
              min: 0.0,
              max: math.max(1.0, _sourceDurationSec),
              activeColor: VDColors.purpleBright,
              inactiveColor: VDColors.bgElevated,
              values: RangeValues(
                clip.startSec
                    .clamp(0.0, math.max(0.0, _sourceDurationSec - 0.5)),
                clip.endSec.clamp(
                  (clip.startSec + 0.5)
                      .clamp(0.5, math.max(1.0, _sourceDurationSec)),
                  math.max(1.0, _sourceDurationSec),
                ),
              ),
              onChanged: (values) {
                setState(() {
                  clip.startSec = double.parse(values.start.toStringAsFixed(1));
                  clip.endSec = double.parse(
                    math.max(values.start + 0.5, values.end).toStringAsFixed(1),
                  );
                  _playheadSec = clip.startSec;
                });
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProEditorToolsCard() {
    final clip = _activeClip;
    final toolLabels = [
      'Caption & Teks',
      'Filter & Warna',
      'Transisi & Gerak',
      'Audio & Template'
    ];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '3. Video Editor Profesional',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: List.generate(toolLabels.length, (i) {
                  final active = _editorToolIndex == i;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label:
                          Text(toolLabels[i], style: const TextStyle(fontSize: 12)),
                      selected: active,
                      selectedColor: VDColors.purplePrimary,
                      onSelected: (_) => setState(() => _editorToolIndex = i),
                    ),
                  );
                }),
              ),
            ),
            const SizedBox(height: 12),
            if (_editorToolIndex == 0) _buildCaptionTool(clip),
            if (_editorToolIndex == 1) _buildColorAndFilterTool(clip),
            if (_editorToolIndex == 2) _buildTransitionAndMotionTool(clip),
            if (_editorToolIndex == 3) _buildAudioAndTemplateTool(clip),
          ],
        ),
      ),
    );
  }

  Widget _buildCaptionTool(ClipItem clip) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Caption & Subtitle',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            OutlinedButton.icon(
              onPressed: () => setState(() {
                clip.captions.add(CaptionSegment(
                  id: 'cap_${DateTime.now().microsecondsSinceEpoch}',
                  startSec: 0.0,
                  endSec: math.min(3.0, clip.durationSec),
                  text: 'Subtitle ${clip.title}',
                ));
              }),
              icon: const Icon(Icons.subtitles_rounded, size: 15),
              label: const Text('Tambah Segmen', style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
        for (final cap in clip.captions) ...[
          const SizedBox(height: 8),
          Row(
            key: ValueKey('${clip.id}/${cap.id}'),
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: cap.text,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(isDense: true, labelText: 'Teks'),
                  onChanged: (v) => setState(() => cap.text = v),
                ),
              ),
              for (final isStart in [true, false]) ...[
                const SizedBox(width: 6),
                SizedBox(
                  width: 54,
                  child: TextFormField(
                    initialValue:
                        (isStart ? cap.startSec : cap.endSec).toStringAsFixed(1),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                        isDense: true, labelText: isStart ? 'Mulai' : 'Akhir'),
                    onChanged: (v) {
                      final n = double.tryParse(v.replaceAll(',', '.'));
                      if (n == null || n < 0) return;
                      setState(() => isStart ? cap.startSec = n : cap.endSec = n);
                    },
                  ),
                ),
              ],
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                onPressed: () => setState(() => clip.captions.remove(cap)),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        const Text('Animasi Teks & Typography',
            style: TextStyle(fontSize: 12, color: VDColors.textSecondary)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: ['Pop Bounce', 'Slide Up', 'Fade Clean', 'Typewriter']
              .map((anim) {
            final current = clip.captions.isNotEmpty
                ? clip.captions.first.animationStyle
                : 'Pop Bounce';
            return ChoiceChip(
              label: Text(anim, style: const TextStyle(fontSize: 11)),
              selected: current == anim,
              selectedColor: VDColors.purplePrimary,
              onSelected: (_) {
                setState(() {
                  if (clip.captions.isNotEmpty) {
                    for (final c in clip.captions) {
                      c.animationStyle = anim;
                    }
                  }
                });
              },
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildColorAndFilterTool(ClipItem clip) {
    final filters = [
      'None',
      'Cinematic Teal',
      'Warm Vintage',
      'Moody Violet',
      'Crisp HDR'
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Filter Cinematic & Color Grading',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: filters.map((f) {
            return ChoiceChip(
              label: Text(f, style: const TextStyle(fontSize: 11)),
              selected: clip.filterPreset == f,
              selectedColor: VDColors.purplePrimary,
              onSelected: (_) => setState(() => clip.filterPreset = f),
            );
          }).toList(),
        ),
        _buildLabeledSlider('Brightness', clip.brightness, -0.5, 0.5,
            (v) => setState(() => clip.brightness = v)),
        _buildLabeledSlider('Contrast', clip.contrast, 0.5, 1.8,
            (v) => setState(() => clip.contrast = v)),
        _buildLabeledSlider('Saturation', clip.saturation, 0.0, 2.0,
            (v) => setState(() => clip.saturation = v)),
        _buildLabeledSlider('Sharpness', clip.sharpness, 0.0, 1.0,
            (v) => setState(() => clip.sharpness = v)),
        _buildLabeledSlider('Background Blur', clip.backgroundBlur, 0.0, 1.0,
            (v) => setState(() => clip.backgroundBlur = v)),
      ],
    );
  }

  Widget _buildTransitionAndMotionTool(ClipItem clip) {
    final transitions = ['None', 'Crossfade', 'Zoom In', 'Slide Left', 'Flash'];
    final motions = ['Ken Burns', 'Smooth Pan', 'Dynamic Shake', 'Static'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Transisi Profesional',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: transitions.map((t) {
            return ChoiceChip(
              label: Text(t, style: const TextStyle(fontSize: 11)),
              selected: clip.transitionIn == t,
              selectedColor: VDColors.purplePrimary,
              onSelected: (_) => setState(() => clip.transitionIn = t),
            );
          }).toList(),
        ),
        const SizedBox(height: 10),
        const Text('Keyframe & Motion Preset',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: motions.map((m) {
            return ChoiceChip(
              label: Text(m, style: const TextStyle(fontSize: 11)),
              selected: clip.motionPreset == m,
              selectedColor: VDColors.purplePrimary,
              onSelected: (_) => setState(() => clip.motionPreset = m),
            );
          }).toList(),
        ),
        _buildLabeledSlider('Zoom In / Out', clip.zoomScale, 0.8, 1.6,
            (v) => setState(() => clip.zoomScale = v)),
      ],
    );
  }

  Widget _buildAudioAndTemplateTool(ClipItem clip) {
    final templates = ['TikTok Viral', 'Reels Clean', 'Shorts Hook', 'Custom'];
    final tracks = ['None', 'Lo-Fi Chill', 'Upbeat Synth', 'Cinematic Pulse'];
    final sfxList = ['None', 'Whoosh', 'Pop Snap', 'Bass Drop'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Template Sosial Media (TikTok / Reels / Shorts)',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: templates.map((tpl) {
            return ChoiceChip(
              label: Text(tpl, style: const TextStyle(fontSize: 11)),
              selected: clip.socialTemplate == tpl,
              selectedColor: VDColors.purplePrimary,
              onSelected: (_) {
                setState(() {
                  clip.socialTemplate = tpl;
                  if (tpl != 'Custom') {
                    _outputSettings.aspectRatio = '9:16';
                  }
                });
              },
            );
          }).toList(),
        ),
        const SizedBox(height: 10),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          activeThumbColor: VDColors.purpleBright,
          title: const Text('Audio Enhancement (Jernihkan Suara)',
              style: TextStyle(fontSize: 13)),
          value: clip.audioEnhance,
          onChanged: (v) => setState(() => clip.audioEnhance = v),
        ),
        _buildLabeledSlider('Volume Klip', clip.volume, 0.0, 2.0,
            (v) => setState(() => clip.volume = v)),
        const Text('Musik Latar & Sound Effect',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: tracks.map((tr) {
            return ChoiceChip(
              label: Text(tr, style: const TextStyle(fontSize: 11)),
              selected: clip.bgMusicTrack == tr,
              selectedColor: VDColors.purplePrimary,
              onSelected: (_) => setState(() => clip.bgMusicTrack = tr),
            );
          }).toList(),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: sfxList.map((sfx) {
            return ChoiceChip(
              label: Text('SFX: $sfx', style: const TextStyle(fontSize: 11)),
              selected: clip.soundEffect == sfx,
              selectedColor: VDColors.purplePrimary,
              onSelected: (_) => setState(() => clip.soundEffect = sfx),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildLabeledSlider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      children: [
        SizedBox(
          width: 112,
          child: Text(label,
              style:
                  const TextStyle(fontSize: 12, color: VDColors.textSecondary)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            activeColor: VDColors.purpleBright,
            inactiveColor: VDColors.bgElevated,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            value.toStringAsFixed(2),
            textAlign: TextAlign.end,
            style: const TextStyle(fontSize: 11, color: VDColors.textPrimary),
          ),
        ),
      ],
    );
  }

  Widget _buildMultiClipAndExportTab() {
    final (w, h) = _outputSettings.resolveDimensions();

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '4. Pengaturan Output MP4',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                ),
                const SizedBox(height: 10),
                const Text('Resolusi',
                    style:
                        TextStyle(fontSize: 12, color: VDColors.textSecondary)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    '360p',
                    '480p',
                    '720p',
                    '1080p',
                    '2K',
                    '4K',
                    'Custom'
                  ].map((res) {
                    return ChoiceChip(
                      label: Text(res, style: const TextStyle(fontSize: 11)),
                      selected: _outputSettings.resolution == res,
                      selectedColor: VDColors.purplePrimary,
                      onSelected: (_) =>
                          setState(() => _outputSettings.resolution = res),
                    );
                  }).toList(),
                ),
                if (_outputSettings.resolution == 'Custom') ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          initialValue: '${_outputSettings.customWidth}',
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                              isDense: true, labelText: 'Lebar (px)'),
                          onChanged: (v) => _outputSettings.customWidth =
                              int.tryParse(v) ?? 1080,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextFormField(
                          initialValue: '${_outputSettings.customHeight}',
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                              isDense: true, labelText: 'Tinggi (px)'),
                          onChanged: (v) => _outputSettings.customHeight =
                              int.tryParse(v) ?? 1920,
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                const Text('Rasio Aspek',
                    style:
                        TextStyle(fontSize: 12, color: VDColors.textSecondary)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: ['9:16', '16:9', '1:1', '4:5'].map((ratio) {
                    return ChoiceChip(
                      label: Text(ratio, style: const TextStyle(fontSize: 11)),
                      selected: _outputSettings.aspectRatio == ratio,
                      selectedColor: VDColors.purplePrimary,
                      onSelected: (_) {
                        setState(() {
                          _outputSettings.aspectRatio = ratio;
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                const Text('FPS',
                    style:
                        TextStyle(fontSize: 12, color: VDColors.textSecondary)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [24, 30, 60].map((fpsVal) {
                    return ChoiceChip(
                      label:
                          Text('$fpsVal FPS', style: const TextStyle(fontSize: 11)),
                      selected: _outputSettings.fps == fpsVal,
                      selectedColor: VDColors.purplePrimary,
                      onSelected: (_) =>
                          setState(() => _outputSettings.fps = fpsVal),
                    );
                  }).toList(),
                ),
                _buildLabeledSlider(
                  'Bitrate (Mbps)',
                  _outputSettings.bitrateMbps.toDouble(),
                  2,
                  35,
                  (v) => setState(() => _outputSettings.bitrateMbps = v.round()),
                ),
                Text(
                  'Format: MP4 • Dimensi: ${w}x$h • ${_outputSettings.fps} FPS • ${_outputSettings.bitrateMbps} Mbps',
                  style: const TextStyle(fontSize: 11, color: VDColors.cyanAccent),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_isExporting)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_exportStatusText,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: _exportProgress,
                    backgroundColor: VDColors.bgElevated,
                    color: VDColors.purpleBright,
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: _exporter.cancel,
                    child: const Text('Batalkan'),
                  ),
                  Text(
                    'Estimasi sisa waktu: ${_estimatedRemaining.inSeconds} detik',
                    style: const TextStyle(
                        fontSize: 11, color: VDColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed:
                    _isExporting ? null : () => _exportClips(exportAll: false),
                icon: const Icon(Icons.file_download_outlined),
                label: Text('Export ${_activeClip.title}'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed:
                    _isExporting ? null : () => _exportClips(exportAll: true),
                style: FilledButton.styleFrom(
                    backgroundColor: VDColors.purplePrimary),
                icon: const Icon(Icons.bolt_rounded),
                label: Text('Export Semua (${_clips.length})'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        const Text(
          'Daftar Seluruh Klip Siap Export',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
        ),
        const SizedBox(height: 8),
        ...List.generate(_clips.length, (idx) {
          final c = _clips[idx];
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: VDColors.purpleSoft,
                child: Text('${idx + 1}',
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.bold)),
              ),
              title: Text(c.title,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 13)),
              subtitle: Text(
                '${c.startSec.toStringAsFixed(1)}s - ${c.endSec.toStringAsFixed(1)}s • Durasi ${c.durationSec.toStringAsFixed(1)}s • ${c.filterPreset}',
                style:
                    const TextStyle(fontSize: 11, color: VDColors.textSecondary),
              ),
              trailing: IconButton(
                icon: const Icon(Icons.edit_rounded, color: VDColors.purpleBright),
                onPressed: () {
                  setState(() {
                    _activeClipIndex = idx;
                    _playheadSec = c.startSec;
                    _navIndex = 0;
                  });
                },
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildFolderTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.folder_special_rounded,
                        color: VDColors.purpleBright),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Folder Penyimpanan Wajib',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 14),
                      ),
                    ),
                    IconButton(
                      onPressed: _refreshExportedFolder,
                      icon: const Icon(Icons.refresh_rounded,
                          color: VDColors.cyanAccent),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: VDColors.bgSecondary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SelectableText(
                    _outputPath,
                    style: const TextStyle(
                        fontSize: 12,
                        color: VDColors.cyanAccent,
                        fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_exportedRecords.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Text(
                'Belum ada file MP4 di folder VDI Konten. Buka tab Multi & Export untuk mengekspor klip Anda.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: VDColors.textSecondary),
              ),
            ),
          )
        else
          ..._exportedRecords.map((rec) {
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      rec.fileName,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      rec.formattedSize,
                      style: const TextStyle(
                          fontSize: 11, color: VDColors.textSecondary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      rec.filePath,
                      style:
                          const TextStyle(fontSize: 10, color: VDColors.textMuted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () async {
                              await _loadLocalVideoPath(rec.filePath);
                              setState(() => _navIndex = 0);
                            },
                            icon: const Icon(Icons.play_arrow_rounded, size: 16),
                            label: const Text('Putar',
                                style: TextStyle(fontSize: 11)),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton(
                            onPressed: () =>
                                _shareVideo(rec, platformHint: 'TikTok'),
                            child: const Text('TikTok',
                                style: TextStyle(fontSize: 11)),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton(
                            onPressed: () =>
                                _shareVideo(rec, platformHint: 'Instagram Reels'),
                            child: const Text('Instagram',
                                style: TextStyle(fontSize: 11)),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton(
                            onPressed: () =>
                                _shareVideo(rec, platformHint: 'YouTube Shorts'),
                            child: const Text('YouTube',
                                style: TextStyle(fontSize: 11)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildBottomNav() {
    return NavigationBar(
      backgroundColor: VDColors.bgSecondary,
      indicatorColor: VDColors.purpleSoft,
      selectedIndex: _navIndex,
      onDestinationSelected: (idx) {
        setState(() => _navIndex = idx);
        if (idx == 2) {
          _refreshExportedFolder();
        }
      },
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.movie_creation_outlined),
          selectedIcon:
              Icon(Icons.movie_creation_rounded, color: VDColors.purpleBright),
          label: 'Studio',
        ),
        NavigationDestination(
          icon: Icon(Icons.layers_outlined),
          selectedIcon: Icon(Icons.layers_rounded, color: VDColors.purpleBright),
          label: 'Multi & Export',
        ),
        NavigationDestination(
          icon: Icon(Icons.folder_outlined),
          selectedIcon: Icon(Icons.folder_rounded, color: VDColors.purpleBright),
          label: 'VDI Konten',
        ),
      ],
    );
  }
}
