import 'package:chewie/chewie.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import '../constants/theme.dart';
import '../services/player.dart';
import 'keep_awake.dart';
import 'video_poster.dart';

/// Khung xem video 16:9 của bài gửi (Bàn làm việc): khung hình đầu + nút phát
/// giữa khung; bấm phát thì nạp trình phát có thanh điều khiển trong khung.
class UploadVideoFrame extends StatefulWidget {
  final String videoUrl;
  final String? posterUrl;
  final String? info; // vd "320 kbps"
  const UploadVideoFrame({super.key, required this.videoUrl, this.posterUrl, this.info});

  @override
  State<UploadVideoFrame> createState() => _UploadVideoFrameState();
}

class _UploadVideoFrameState extends State<UploadVideoFrame> {
  VideoPlayerController? _ctl;
  ChewieController? _chewie;
  bool _loading = false;
  bool _failed = false;

  @override
  void dispose() {
    _chewie?.dispose();
    _ctl?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (_loading || _chewie != null) return;
    setState(() { _loading = true; _failed = false; });
    try { context.read<PlayerProvider>().pause(); } catch (_) {}
    final ctl = VideoPlayerController.networkUrl(Uri.parse(widget.videoUrl));
    try {
      await ctl.initialize();
      if (!mounted) { ctl.dispose(); return; }
      setState(() {
        _ctl = ctl;
        _chewie = ChewieController(videoPlayerController: ctl, autoPlay: true, allowFullScreen: true, allowMuting: true);
        _loading = false;
      });
    } catch (_) {
      ctl.dispose();
      if (mounted) setState(() { _loading = false; _failed = true; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ratio = (_ctl?.value.aspectRatio ?? 0) > 0 ? _ctl!.value.aspectRatio : 16 / 9;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 880),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: AspectRatio(
          aspectRatio: ratio,
          child: Container(
            color: const Color(0xFF120E0E),
            child: _chewie != null
                ? KeepAwakeWhilePlaying(controller: _ctl!, child: Chewie(controller: _chewie!))
                : _poster(),
          ),
        ),
      ),
    );
  }

  Widget _poster() {
    final poster = widget.posterUrl ?? '';
    return Stack(fit: StackFit.expand, children: [
      if (poster.isNotEmpty)
        Image.network(poster, fit: BoxFit.cover, errorBuilder: (_, _, _) => VideoPoster(videoUrl: widget.videoUrl))
      else
        VideoPoster(videoUrl: widget.videoUrl),
      const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
        begin: Alignment.bottomCenter, end: Alignment.center,
        colors: [Color(0xC7000000), Color(0x00000000)],
      ))),
      Center(
        child: _loading
            ? const SizedBox(width: 40, height: 40, child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white))
            : Material(
                color: AppColors.wine,
                shape: const CircleBorder(),
                elevation: 6,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _start,
                  child: const SizedBox(width: 76, height: 76, child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 44, semanticLabel: 'Phát video')),
                ),
              ),
      ),
      if (_failed)
        Positioned(left: 20, right: 20, top: 16, child: Text('Chưa phát được video này, bấm để thử lại.', textAlign: TextAlign.center,
            style: body(const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)))),
      if ((widget.info ?? '').isNotEmpty)
        Positioned(right: 20, bottom: 14, child: Text(widget.info!,
            style: body(const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFFD9CFCD))))),
    ]);
  }
}
