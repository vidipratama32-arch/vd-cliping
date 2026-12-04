import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

class ExportCancelled implements Exception {}

/// Satu gambar caption yang ditempel pada rentang waktu tertentu.
class CaptionLayer {
  final String path;
  final double start;
  final double end;
  final String style;
  CaptionLayer(this.path, this.start, this.end, this.style);
}

class FFmpegPipelineBuilder {
  static String _n(double v) => v.toStringAsFixed(3);

  static List<String> buildArguments({
    required String inputPath,
    required String outputPath,
    required ClipItem clip,
    required OutputSettings settings,
    required bool hasAudio,
    required List<CaptionLayer> captions,
  }) {
    final (w, h) = settings.resolveDimensions();
    final fps = settings.fps;
    final dur = _n(clip.durationSec);
    final inputs = <String>['-ss', _n(clip.startSec), '-t', dur, '-i', inputPath];
    var count = 1;
    int addInput(List<String> args) {
      inputs.addAll(args);
      return count++;
    }

    final graph = <String>[];

    // 1. Bingkai sesuai rasio aspek (latar blur atau hitam)
    const base = '[0:v]setpts=PTS-STARTPTS';
    if (clip.backgroundBlur > 0.05) {
      final radius = math.max(1, (clip.backgroundBlur * 18).round());
      graph
        ..add('$base,fps=$fps,split[bg][fg]')
        ..add('[bg]scale=$w:$h:force_original_aspect_ratio=increase,crop=$w:$h,'
            'boxblur=$radius:2[blur]')
        ..add('[fg]scale=$w:$h:force_original_aspect_ratio=decrease:force_divisible_by=2[fit]')
        ..add('[blur][fit]overlay=(W-w)/2:(H-h)/2,setsar=1[framed]');
    } else {
      graph.add('$base,fps=$fps,scale=$w:$h:force_original_aspect_ratio=decrease:force_divisible_by=2,'
          'pad=$w:$h:(ow-iw)/2:(oh-ih)/2:black,setsar=1[framed]');
    }

    // 2. Zoom, gerak, warna, transisi
    final chain = <String>[];
    var z = _n(clip.zoomScale);
    var x = 'iw/2-iw/zoom/2';
    var y = 'ih/2-ih/zoom/2';
    switch (clip.motionPreset) {
      case 'Ken Burns':
        z = '$z+0.06*abs(sin(it*0.7))';
      case 'Smooth Pan':
        z = 'max($z,1.08)';
        x = '(iw-iw/zoom)*(0.5+0.5*sin(it*1.4))';
      case 'Dynamic Shake':
        z = 'max($z,1.04)';
        x = '(iw-iw/zoom)*(0.5+0.4*sin(it*23))';
        y = '(ih-ih/zoom)*(0.5+0.4*cos(it*29))';
    }
    if (clip.transitionIn == 'Zoom In') z = '($z)+0.25*max(0,1-it/0.6)';
    final animated = clip.motionPreset != 'Static' || clip.transitionIn == 'Zoom In';
    if (clip.zoomScale < 1.0 && !animated) {
      final sw = (w * clip.zoomScale / 2).round() * 2;
      final sh = (h * clip.zoomScale / 2).round() * 2;
      chain.add('scale=$sw:$sh,pad=$w:$h:(ow-iw)/2:(oh-ih)/2:black');
    } else if (animated || clip.zoomScale > 1.001) {
      chain.add("zoompan=z='max(1,$z)':x='$x':y='$y':d=1:s=${w}x$h:fps=$fps");
    }
    chain.add('eq=brightness=${_n(clip.brightness)}:contrast=${_n(clip.contrast)}'
        ':saturation=${_n(clip.saturation)}');
    final preset = switch (clip.filterPreset) {
      'Cinematic Teal' => 'colorbalance=rs=-0.08:gs=0.04:bs=0.14',
      'Warm Vintage' => 'colorbalance=rs=0.14:gs=0.05:bs=-0.10',
      'Moody Violet' => 'colorbalance=rs=0.06:gs=-0.04:bs=0.16',
      'Crisp HDR' => 'unsharp=5:5:1.0:5:5:0.0',
      _ => null,
    };
    if (preset != null) chain.add(preset);
    if (clip.sharpness > 0.01) chain.add('unsharp=5:5:${_n(clip.sharpness)}:5:5:0.0');
    chain.add('setsar=1');
    if (clip.transitionIn == 'Crossfade') chain.add('fade=t=in:st=0:d=0.5');
    if (clip.transitionIn == 'Flash') chain.add('fade=t=in:st=0:d=0.35:color=white');
    graph.add('[framed]${chain.join(',')}[v0]');
    var video = 'v0';

    if (clip.transitionIn == 'Slide Left') {
      graph
        ..add('color=c=black:s=${w}x$h:r=$fps:d=$dur[black]')
        ..add("[black][$video]overlay=x='W*max(0,1-t/0.45)':y=0:shortest=1[slid]");
      video = 'slid';
    }

    // 3. Caption (gambar PNG transparan seukuran video)
    for (var i = 0; i < captions.length; i++) {
      final c = captions[i];
      final idx = addInput(
          ['-loop', '1', '-framerate', '$fps', '-t', dur, '-i', c.path]);
      var layer = '$idx:v';
      var pos = 'x=0:y=0';
      if (c.style == 'Fade Clean') {
        graph.add('[$layer]format=rgba,fade=t=in:st=${_n(c.start)}:d=0.3:alpha=1[f$i]');
        layer = 'f$i';
      } else if (c.style == 'Slide Up') {
        pos = "x=0:y='H*0.12*max(0,1-(t-${_n(c.start)})/0.3)'";
      } else if (c.style == 'Pop Bounce') {
        pos = "x=0:y='-H*0.02*sin(PI*min(1,max(0,(t-${_n(c.start)})/0.35)))'";
      }
      graph.add("[$video][$layer]overlay=$pos:"
          "enable='gte(t,${_n(c.start)})*lt(t,${_n(c.end)})'[c$i]");
      video = 'c$i';
    }
    graph.add('[$video]format=yuv420p[vout]');

    // 4. Audio: suara asli + musik & efek yang disintesis FFmpeg
    var source = '0:a:0';
    if (!hasAudio) {
      source = '${addInput(['-f', 'lavfi', '-t', dur, '-i', 'anullsrc=r=48000:cl=stereo'])}:a';
    }
    final voice = <String>['asetpts=PTS-STARTPTS', 'aresample=48000'];
    if (clip.audioEnhance) {
      voice.add('highpass=f=80,lowpass=f=14000,'
          'acompressor=threshold=-18dB:ratio=3:attack=10:release=120');
    }
    voice.add('volume=${_n(clip.volume)},aformat=channel_layouts=stereo,apad');
    graph.add('[$source]${voice.join(',')}[a0]');
    final mix = <String>['[a0]'];

    final music = switch (clip.bgMusicTrack) {
      'Lo-Fi Chill' =>
        '0.12*(sin(2*PI*220*t)+sin(2*PI*261.63*t)+sin(2*PI*329.63*t))*(0.6+0.4*sin(2*PI*0.5*t))',
      'Upbeat Synth' =>
        '0.25*sin(2*PI*(330+110*floor(mod(t*4,4)))*t)*exp(-6*mod(t,0.25))',
      'Cinematic Pulse' =>
        '0.45*sin(2*PI*55*t)*exp(-3*mod(t,1))+0.08*sin(2*PI*110*t)',
      _ => null,
    };
    final effect = switch (clip.soundEffect) {
      'Whoosh' => '0.5*(random(0)-0.5)*sin(PI*min(t/0.6,1))',
      'Pop Snap' => '0.8*sin(2*PI*900*t)*exp(-35*t)',
      'Bass Drop' => '0.8*sin(2*PI*(120*t-45*t*t))*exp(-2*t)',
      _ => null,
    };
    void addSynth(String expr, String length, double volume, String label) {
      final idx = addInput(
          ['-f', 'lavfi', '-t', length, '-i', "aevalsrc='$expr':s=48000"]);
      graph.add('[$idx:a]volume=${_n(volume)},aformat=channel_layouts=stereo[$label]');
      mix.add('[$label]');
    }

    if (music != null) addSynth(music, dur, clip.bgMusicVolume, 'music');
    if (effect != null) addSynth(effect, '0.8', 0.7, 'sfx');
    graph.add(mix.length == 1
        ? '[a0]anull[aout]'
        : '${mix.join()}amix=inputs=${mix.length}:duration=first:normalize=0,'
            'alimiter=limit=0.95[aout]');

    return [
      '-y', ...inputs,
      '-filter_complex', graph.join(';'),
      '-map', '[vout]', '-map', '[aout]',
      '-t', dur, '-r', '$fps',
      '-c:v', 'libx264', '-preset', 'veryfast',
      '-b:v', '${settings.bitrateMbps}M',
      '-c:a', 'aac', '-b:a', '192k',
      '-movflags', '+faststart', outputPath,
    ];
  }
}

class ClipExporter {
  int? _sessionId;
  bool _cancelled = false;

  void reset() => _cancelled = false;

  void cancel() {
    _cancelled = true;
    final id = _sessionId;
    if (id != null) FFmpegKit.cancel(id);
  }

  Future<void> export({
    required String inputPath,
    required String outputPath,
    required ClipItem clip,
    required OutputSettings settings,
    required void Function(double) onProgress,
  }) async {
    if (_cancelled) throw ExportCancelled();
    final probe = await FFprobeKit.getMediaInformation(inputPath);
    final info = probe.getMediaInformation();
    if (info == null) throw Exception('Video sumber tidak dapat dibaca.');
    final hasAudio = info.getStreams().any((s) => s.getType() == 'audio');

    final tmp = await (await getTemporaryDirectory()).createTemp('caption');
    try {
      final (w, h) = settings.resolveDimensions();
      final layers = await _renderCaptions(clip, w, h, tmp.path);
      if (_cancelled) throw ExportCancelled();
      final args = FFmpegPipelineBuilder.buildArguments(
        inputPath: inputPath,
        outputPath: outputPath,
        clip: clip,
        settings: settings,
        hasAudio: hasAudio,
        captions: layers,
      );
      final done = Completer<void>();
      final session = await FFmpegKit.executeWithArgumentsAsync(
        args,
        (session) async {
          final code = await session.getReturnCode();
          if (ReturnCode.isSuccess(code)) {
            done.complete();
          } else if (ReturnCode.isCancel(code)) {
            done.completeError(ExportCancelled());
          } else {
            final log = (await session.getOutput() ?? '').trim().split('\n');
            done.completeError(Exception(
                'FFmpeg kode $code: ${log.skip(math.max(0, log.length - 4)).join(' | ')}'));
          }
        },
        null,
        (stats) => onProgress(
            (stats.getTime() / (clip.durationSec * 1000)).clamp(0.0, 1.0).toDouble()),
      );
      _sessionId = session.getSessionId();
      if (_cancelled) cancel();
      try {
        await done.future;
      } catch (_) {
        final partial = File(outputPath);
        if (await partial.exists()) await partial.delete();
        rethrow;
      }
    } finally {
      _sessionId = null;
      await tmp.delete(recursive: true);
    }
  }

  Future<List<CaptionLayer>> _renderCaptions(
      ClipItem clip, int w, int h, String dir) async {
    final layers = <CaptionLayer>[];
    for (final cap in clip.captions) {
      final end = math.min(cap.endSec, clip.durationSec);
      if (cap.text.trim().isEmpty || end <= cap.startSec) continue;
      final chars = cap.text.runes.toList();
      final steps = cap.animationStyle == 'Typewriter' ? math.min(12, chars.length) : 1;
      final typing = math.min(1.2, (end - cap.startSec) * 0.6);
      for (var s = 1; s <= steps; s++) {
        final visible = (chars.length * s / steps).ceil();
        final path = '$dir/${layers.length}.png';
        await _drawCaption(cap, String.fromCharCodes(chars.take(visible)), w, h, path);
        layers.add(CaptionLayer(
          path,
          cap.startSec + typing * (s - 1) / steps,
          s == steps ? end : cap.startSec + typing * s / steps,
          cap.animationStyle,
        ));
      }
    }
    return layers;
  }

  Future<void> _drawCaption(
      CaptionSegment cap, String text, int w, int h, String path) async {
    final size = math.min(w, h) * 0.058;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: cap.textColor, fontSize: size, fontWeight: FontWeight.w700),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: w * 0.84);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final top = math.max(0.0, h * 0.84 - painter.height);
    final left = (w - painter.width) / 2;
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(left - size * 0.5, top - size * 0.3,
            painter.width + size, painter.height + size * 0.6),
        ui.Radius.circular(size * 0.35),
      ),
      ui.Paint()..color = cap.bgColor,
    );
    painter.paint(canvas, ui.Offset(left, top));
    final picture = recorder.endRecording();
    final image = await picture.toImage(w, h);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(path).writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
    image.dispose();
    picture.dispose();
    painter.dispose();
  }
}
