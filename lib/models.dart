import 'dart:math' as math;

import 'package:flutter/material.dart';

// ============================================================================
// DATA MODELS FOR MULTI-CLIPPING & PRO EDITOR
// ============================================================================

class CaptionSegment {
  String id;
  double startSec;
  double endSec;
  String text;
  String animationStyle;
  Color textColor;
  Color bgColor;

  CaptionSegment({
    required this.id,
    required this.startSec,
    required this.endSec,
    required this.text,
    this.animationStyle = 'Pop Bounce',
    this.textColor = Colors.white,
    this.bgColor = const Color(0xCC8B5CF6),
  });
}

class ClipItem {
  String id;
  String title;
  double startSec;
  double endSec;
  String filterPreset;
  String transitionIn;
  double brightness;
  double contrast;
  double saturation;
  double sharpness;
  double backgroundBlur;
  double zoomScale;
  double volume;
  bool audioEnhance;
  String bgMusicTrack;
  double bgMusicVolume;
  String soundEffect;
  String motionPreset;
  String socialTemplate;
  String aspectRatio;
  List<CaptionSegment> captions;
  bool isSelected;

  ClipItem({
    required this.id,
    required this.title,
    required this.startSec,
    required this.endSec,
    this.filterPreset = 'Cinematic Teal',
    this.transitionIn = 'Crossfade',
    this.brightness = 0.0,
    this.contrast = 1.08,
    this.saturation = 1.12,
    this.sharpness = 0.25,
    this.backgroundBlur = 0.35,
    this.zoomScale = 1.05,
    this.volume = 1.0,
    this.audioEnhance = true,
    this.bgMusicTrack = 'Lo-Fi Chill',
    this.bgMusicVolume = 0.25,
    this.soundEffect = 'Whoosh',
    this.motionPreset = 'Ken Burns',
    this.socialTemplate = 'TikTok Viral',
    this.aspectRatio = '9:16',
    List<CaptionSegment>? captions,
    this.isSelected = false,
  }) : captions = captions ?? [];

  double get durationSec => math.max(0.5, endSec - startSec);

  ClipItem copyWith({
    String? id,
    String? title,
    double? startSec,
    double? endSec,
    String? filterPreset,
    String? transitionIn,
    double? brightness,
    double? contrast,
    double? saturation,
    double? sharpness,
    double? backgroundBlur,
    double? zoomScale,
    double? volume,
    bool? audioEnhance,
    String? bgMusicTrack,
    double? bgMusicVolume,
    String? soundEffect,
    String? motionPreset,
    String? socialTemplate,
    String? aspectRatio,
    List<CaptionSegment>? captions,
    bool? isSelected,
  }) {
    return ClipItem(
      id: id ?? this.id,
      title: title ?? this.title,
      startSec: startSec ?? this.startSec,
      endSec: endSec ?? this.endSec,
      filterPreset: filterPreset ?? this.filterPreset,
      transitionIn: transitionIn ?? this.transitionIn,
      brightness: brightness ?? this.brightness,
      contrast: contrast ?? this.contrast,
      saturation: saturation ?? this.saturation,
      sharpness: sharpness ?? this.sharpness,
      backgroundBlur: backgroundBlur ?? this.backgroundBlur,
      zoomScale: zoomScale ?? this.zoomScale,
      volume: volume ?? this.volume,
      audioEnhance: audioEnhance ?? this.audioEnhance,
      bgMusicTrack: bgMusicTrack ?? this.bgMusicTrack,
      bgMusicVolume: bgMusicVolume ?? this.bgMusicVolume,
      soundEffect: soundEffect ?? this.soundEffect,
      motionPreset: motionPreset ?? this.motionPreset,
      socialTemplate: socialTemplate ?? this.socialTemplate,
      aspectRatio: aspectRatio ?? this.aspectRatio,
      captions: captions ??
          this
              .captions
              .map(
                (c) => CaptionSegment(
                  id: c.id,
                  startSec: c.startSec,
                  endSec: c.endSec,
                  text: c.text,
                  animationStyle: c.animationStyle,
                  textColor: c.textColor,
                  bgColor: c.bgColor,
                ),
              )
              .toList(),
      isSelected: isSelected ?? this.isSelected,
    );
  }
}

class OutputSettings {
  String resolution;
  int customWidth;
  int customHeight;
  String aspectRatio;
  int fps;
  int bitrateMbps;
  String qualityPreset;

  OutputSettings({
    this.resolution = '1080p',
    this.customWidth = 1080,
    this.customHeight = 1920,
    this.aspectRatio = '9:16',
    this.fps = 30,
    this.bitrateMbps = 10,
    this.qualityPreset = 'High',
  });

  (int, int) resolveDimensions() {
    switch (resolution) {
      case '360p':
        return _byRatio(360, 640);
      case '480p':
        return _byRatio(480, 854);
      case '720p':
        return _byRatio(720, 1280);
      case '1080p':
        return _byRatio(1080, 1920);
      case '2K':
        return _byRatio(1440, 2560);
      case '4K':
        return _byRatio(2160, 3840);
      case 'Custom':
      default:
        final w = customWidth.clamp(240, 4096);
        final h = customHeight.clamp(240, 4096);
        return (w % 2 == 0 ? w : w + 1, h % 2 == 0 ? h : h + 1);
    }
  }

  (int, int) _byRatio(int shortSide, int longSide) {
    switch (aspectRatio) {
      case '16:9':
        return (longSide, shortSide);
      case '1:1':
        return (shortSide, shortSide);
      case '4:5':
        return (shortSide, ((shortSide * 5) / 4).round() ~/ 2 * 2);
      case '9:16':
      default:
        return (shortSide, longSide);
    }
  }
}

class ExportedVideoRecord {
  final String filePath;
  final String fileName;
  final DateTime exportedAt;
  final int fileSizeBytes;

  ExportedVideoRecord({
    required this.filePath,
    required this.fileName,
    required this.exportedAt,
    required this.fileSizeBytes,
  });

  String get formattedSize {
    if (fileSizeBytes < 1024 * 1024) {
      return '${(fileSizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(fileSizeBytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

