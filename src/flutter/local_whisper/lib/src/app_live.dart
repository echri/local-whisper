part of 'app.dart';

class LivePage extends StatefulWidget {
  const LivePage({
    super.key,
    required this.session,
    required this.models,
    required this.preferred,
    required this.blocked,
    required this.progress,
    required this.errors,
    required this.onInstall,
    required this.onCancel,
    required this.onDiscard,
    required this.onRemove,
    required this.onCopy,
  });
  final LiveSession session;
  final List<LocalModel> models;
  final String preferred;
  final bool blocked;
  final Map<String, ValueNotifier<DownloadProgress?>> progress;
  final Map<String, String> errors;
  final ValueChanged<LocalModel> onInstall, onCancel, onDiscard, onRemove;
  final ValueChanged<String> onCopy;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  LiveOptions? _options;
  final _scroll = ScrollController();
  bool _following = true;
  bool _switching = false;
  int _lastCount = 0;
  String _lastPartial = '';
  LiveSession get live => widget.session;

  @override
  void initState() {
    super.initState();
    live.addListener(_changed);
    _load();
  }

  Future<void> _load() async {
    final selected = await LiveOptions.load(
      widget.preferred,
    ).catchError((_) => const LiveOptions());
    if (mounted) {
      setState(() {
        _options = selected;
        _following = selected.follow;
      });
    }
  }

  @override
  void dispose() {
    live.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final changed =
        _lastCount != live.cues.length || _lastPartial != live.partial;
    _lastCount = live.cues.length;
    _lastPartial = live.partial;
    setState(() {});
    if (changed && _following) _bottom();
  }

  void _bottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients && _following) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _configure() async {
    final result = await Navigator.of(context).push<LiveOptions>(
      MaterialPageRoute(builder: (_) => LiveSettingsPage(initial: _options!)),
    );
    if (result != null && mounted) {
      setState(() {
        _options = result;
        _following = result.follow;
      });
      // Keep install and repair actions visible below a previous transcript.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  Future<void> _selectProvider(bool cloud) async {
    if (live.active || _switching || cloud == _options!.openAI) return;
    final options = _options!.copyWith(openAI: cloud);
    setState(() => _switching = true);
    try {
      await options.save();
      if (mounted) setState(() => _options = options);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the Live provider.')),
        );
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final options = _options;
    if (options == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final model = widget.models
        .where((m) => m.id == options.modelId)
        .firstOrNull;
    final cloud = options.openAI;
    final progress = widget.progress[options.modelId];
    final ready =
        cloud ||
        (model != null &&
            model.state == ModelInstallState.installed &&
            model.localPath?.isNotEmpty == true);
    final phase = live.phase;
    final hasText = live.cues.isNotEmpty;
    final style = Theme.of(context).textTheme;
    final title = switch (phase) {
      LivePhase.idle => 'Live',
      LivePhase.loading => 'Starting…',
      LivePhase.listening => 'Listening',
      LivePhase.draining => 'Finishing…',
      LivePhase.paused => 'Paused',
      LivePhase.finished => 'Live',
    };
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: style.headlineSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (live.active || live.elapsedMs > 0)
                Text(liveTime(live.elapsedMs), style: style.titleMedium),
              if (!live.active)
                TextButton.icon(
                  onPressed: _switching ? null : _configure,
                  icon: const Icon(Icons.tune_rounded),
                  label: const Text('Live settings'),
                ),
              if (!live.active &&
                  !cloud &&
                  model != null &&
                  model.id == ModelStore.streamingId &&
                  ready)
                IconButton(
                  tooltip: 'Remove Zipformer',
                  onPressed: () => widget.onRemove(model),
                  icon: const Icon(Icons.delete_outline),
                ),
            ],
          ),
        ),
        if (!live.active)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: _LiveProvider(
              cloud: cloud,
              onChanged: _switching ? null : _selectProvider,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Row(
            children: [
              Icon(
                cloud ? Icons.cloud_upload_outlined : Icons.lock_outline,
                size: 16,
                color: cloud ? AppPalette.sky : AppPalette.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  cloud
                      ? 'OpenAI Live Transcribe'
                      : '${model?.name ?? "Select a local model"} · ${options.streaming ? "Streaming" : "Windowed"}',
                  style: style.bodyMedium,
                ),
              ),
              if (cloud && !live.active)
                TextButton.icon(
                  icon: const Icon(Icons.key_rounded),
                  label: const Text('API key'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => OpenAIKeyDialog(keys: live.keys),
                  ),
                ),
              if (!_following && live.active)
                IconButton(
                  tooltip: 'Follow captions',
                  onPressed: () {
                    setState(() => _following = true);
                    _bottom();
                  },
                  icon: const Icon(Icons.vertical_align_bottom),
                ),
            ],
          ),
        ),
        if (live.active)
          LinearProgressIndicator(
            value: phase == LivePhase.loading || phase == LivePhase.draining
                ? null
                : live.level,
            semanticsLabel: 'Microphone level',
          ),
        if (phase == LivePhase.listening && live.meter != null)
          _AudioMonitor(live.meter!),
        if (live.lagMs > 2000)
          Text('Catching up · ${live.lagMs ~/ 1000} s behind'),
        Expanded(
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (event) {
              if (event.dragDetails != null &&
                  _following &&
                  event.metrics.extentAfter > 24) {
                setState(() => _following = false);
              }
              return false;
            },
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.all(16),
              itemCount: live.cues.length + 1,
              itemBuilder: (context, index) {
                if (index == live.cues.length) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (live.partial.isNotEmpty)
                        _caption(live.partial, options, partial: true)
                      else if (!hasText && live.error == null)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Text(switch (phase) {
                            LivePhase.idle when cloud =>
                              'Live captions use gpt-live-transcribe. No local model download is needed.',
                            LivePhase.idle =>
                              options.streaming
                                  ? 'English captions update as you speak.'
                                  : 'Captions update in short sections and settle when you pause.',
                            LivePhase.listening => 'Listening for speech…',
                            LivePhase.finished => 'No speech detected.',
                            _ => '',
                          }, style: style.titleMedium),
                        ),
                      if (!ready && model != null && !live.active)
                        _Panel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(model.name, style: style.titleLarge),
                              const SizedBox(height: 8),
                              Text(model.description),
                              const SizedBox(height: 12),
                              if (progress != null) ...[
                                _DownloadProgressView(
                                  model: model,
                                  progress: progress,
                                ),
                                TextButton(
                                  onPressed: () => widget.onCancel(model),
                                  child: const Text('Stop download'),
                                ),
                              ] else ...[
                                FilledButton.icon(
                                  onPressed: () => widget.onInstall(model),
                                  icon: const Icon(Icons.download),
                                  label: Text(
                                    model.hasPartialDownload
                                        ? 'Resume download'
                                        : 'Download · ${model.sizeLabel}',
                                  ),
                                ),
                                if (model.hasPartialDownload)
                                  TextButton(
                                    onPressed: () => widget.onDiscard(model),
                                    child: const Text(
                                      'Discard partial download',
                                    ),
                                  ),
                              ],
                              if (widget.errors[model.id]
                                  case final String message)
                                _InlineNotice(text: message),
                            ],
                          ),
                        ),
                      if (live.error case final String message)
                        _InlineNotice(text: message),
                      if (live.saveError case final String message) ...[
                        _InlineNotice(text: message),
                        TextButton(
                          onPressed: live.checkpoint,
                          child: const Text('Retry save'),
                        ),
                      ],
                      if (!live.active && live.audioFile != null)
                        const Text(
                          'Export the temporary WAV before starting another session or closing the app.',
                        ),
                    ],
                  );
                }
                final cue = live.cues[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        liveTime(cue.startMs),
                        style: style.labelMedium?.copyWith(
                          color: AppPalette.sky,
                        ),
                      ),
                      const SizedBox(height: 3),
                      _caption(cue.text, options),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        if (cloud)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              live.active
                  ? phase == LivePhase.paused
                        ? 'OpenAI paused. Microphone off.'
                        : 'Cloud transcription · api.openai.com'
                  : 'Starting sends microphone audio to OpenAI. Internet and paid API access are required.',
              style: style.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
        if (!live.active && (hasText || live.audioFile != null))
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (hasText)
                TextButton.icon(
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy'),
                  onPressed: () => widget.onCopy(liveExport(live.cues, 'txt')),
                ),
              if (hasText && live.saveError == null)
                const Flexible(
                  child: Text('Saved to History', textAlign: TextAlign.center),
                ),
              LiveExportButton(cues: live.cues, audio: live.audioFile),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
          child: Row(
            children: [
              if (!live.active)
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.mic),
                    label: Text(
                      widget.blocked
                          ? 'Recorder busy'
                          : cloud
                          ? 'Start OpenAI Live'
                          : ready
                          ? 'Start listening'
                          : 'Choose model',
                    ),
                    onPressed: widget.blocked || _switching
                        ? null
                        : !ready
                        ? _configure
                        : () {
                            _following = options.follow;
                            live.start(cloud ? null : model, options);
                          },
                  ),
                )
              else if (phase == LivePhase.listening ||
                  phase == LivePhase.paused) ...[
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: phase == LivePhase.paused
                        ? live.resume
                        : () => live.stop(pause: true),
                    icon: Icon(
                      phase == LivePhase.paused
                          ? Icons.play_arrow
                          : Icons.pause,
                    ),
                    label: Text(phase == LivePhase.paused ? 'Resume' : 'Pause'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => live.stop(),
                    icon: const Icon(Icons.stop),
                    label: const Text('Stop'),
                  ),
                ),
              ] else
                const Expanded(
                  child: Center(child: CircularProgressIndicator()),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _caption(String text, LiveOptions options, {bool partial = false}) =>
      Text(
        text,
        textDirection: _transcriptDirection(text),
        style: TextStyle(
          fontSize: options[LiveParam.font].toDouble(),
          height: 1.38,
          color: partial
              ? AppPalette.accent
              : Theme.of(context).colorScheme.onSurface,
        ),
      );
}

class LiveExportButton extends StatelessWidget {
  const LiveExportButton({super.key, required this.cues, this.audio});
  final List<LiveCue> cues;
  final File? audio;
  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'Export live session',
    icon: const Icon(Icons.save_alt),
    itemBuilder: (_) => [
      if (cues.isNotEmpty) ...[
        const PopupMenuItem(value: 'txt', child: Text('Plain text (.txt)')),
        const PopupMenuItem(value: 'md', child: Text('Markdown (.md)')),
        const PopupMenuItem(value: 'srt', child: Text('Subtitles (.srt)')),
      ],
      if (audio != null)
        const PopupMenuItem(value: 'wav', child: Text('Audio (.wav)')),
    ],
    onSelected: (format) async {
      try {
        final saved = await exportLive(
          cues,
          format,
          audio: format == 'wav' ? audio : null,
        );
        if (saved && context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('File saved')));
        }
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Could not export. Try another folder.'),
            ),
          );
        }
      }
    },
  );
}
