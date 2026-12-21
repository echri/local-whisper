part of 'app.dart';

class _LiveProvider extends StatelessWidget {
  const _LiveProvider({required this.cloud, required this.onChanged});
  final bool cloud;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: SegmentedButton<bool>(
      segments: const [
        ButtonSegment(value: false, label: Text('On device')),
        ButtonSegment(value: true, label: Text('OpenAI')),
      ],
      selected: {cloud},
      onSelectionChanged: onChanged == null
          ? null
          : (s) => onChanged!(s.single),
    ),
  );
}

class LiveSettingsPage extends StatefulWidget {
  const LiveSettingsPage({super.key, required this.initial});
  final LiveOptions initial;
  @override
  State<LiveSettingsPage> createState() => _LiveSettingsPageState();
}

class _LiveSettingsPageState extends State<LiveSettingsPage> {
  late LiveOptions options = widget.initial;
  bool saving = false;
  int resets = 0;
  void change(LiveOptions next) => setState(() => options = next);

  Widget _slider(LiveParam p) {
    final value = options[p];
    final display = '$value ${p.unit}'.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(p.label)),
            Text(display, style: const TextStyle(color: AppPalette.accent)),
          ],
        ),
        Slider(
          min: p.min.toDouble(),
          max: p.max.toDouble(),
          divisions: (p.max - p.min) ~/ p.step,
          value: value.toDouble(),
          label: display,
          semanticFormatterCallback: (v) => '${v.round()} ${p.unit}',
          onChanged: (v) =>
              change(options.copyWith(param: p, value: v.round())),
        ),
      ],
    );
  }

  Future<void> _save() async {
    if (options.openAI && options.hintError != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(options.hintError!)));
      return;
    }
    setState(() => saving = true);
    try {
      await options.save();
      if (mounted) Navigator.pop(context, options);
    } catch (_) {
      if (!mounted) return;
      setState(() => saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save Live settings.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final streaming = options.streaming;
    final isQwen = options.modelId == LiveOptions.qwen;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live settings'),
        actions: [
          TextButton(
            onPressed: saving ? null : _save,
            child: const Text('Save'),
          ),
        ],
      ),
      body: SafeArea(
        child: AbsorbPointer(
          absorbing: saving,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _LiveProvider(
                cloud: options.openAI,
                onChanged: (v) => change(options.copyWith(openAI: v)),
              ),
              if (!options.openAI) ...[
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Windowed')),
                    ButtonSegment(value: true, label: Text('Streaming')),
                  ],
                  selected: {streaming},
                  onSelectionChanged: (s) => change(
                    options.copyWith(
                      modelId: s.single
                          ? ModelStore.streamingId
                          : options.windowModel,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              _Panel(
                child: Column(
                  key: ValueKey(resets),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (options.openAI) ...[
                      Text(
                        'OpenAI Live Transcribe',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'gpt-live-transcribe sends audio and any hints below to OpenAI. API charges apply.',
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        initialValue: options.delay,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Caption delay',
                        ),
                        items: [
                          for (final delay in LiveOptions.delays)
                            DropdownMenuItem(
                              value: delay,
                              child: Text(switch (delay) {
                                'minimal' => 'Minimal',
                                'low' => 'Low',
                                'medium' => 'Medium',
                                'high' => 'High',
                                _ => 'Extra high',
                              }),
                            ),
                        ],
                        onChanged: (value) =>
                            change(options.copyWith(delay: value)),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Lower delay shows text sooner. Higher delay gives the model more context.',
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        initialValue: options.languages,
                        decoration: const InputDecoration(
                          labelText: 'Language codes (optional)',
                          hintText: 'en, es, zh-tw',
                        ),
                        autocorrect: false,
                        onChanged: (v) =>
                            change(options.copyWith(languages: v)),
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        initialValue: options.keywords,
                        decoration: const InputDecoration(
                          labelText: 'Keywords (optional)',
                          hintText: 'Names, acronyms, terms',
                        ),
                        onChanged: (v) => change(options.copyWith(keywords: v)),
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        initialValue: options.prompt,
                        decoration: const InputDecoration(
                          labelText: 'Context (optional)',
                          hintText: 'Describe the recording',
                        ),
                        maxLines: 3,
                        minLines: 1,
                        onChanged: (v) => change(options.copyWith(prompt: v)),
                      ),
                      const SizedBox(height: 18),
                      _slider(LiveParam.cloudQuiet),
                      _slider(LiveParam.cloudPhrase),
                      _slider(LiveParam.cloudThreshold),
                    ] else if (streaming) ...[
                      Text(
                        'Zipformer English',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'English only. Greedy search favors speed. Beam search compares alternative phrases.',
                      ),
                      const SizedBox(height: 14),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('Greedy')),
                          ButtonSegment(value: true, label: Text('Beam')),
                        ],
                        selected: {options.beam},
                        onSelectionChanged: (s) =>
                            change(options.copyWith(beam: s.single)),
                      ),
                      const SizedBox(height: 16),
                      if (options.beam) _slider(LiveParam.paths),
                      _slider(LiveParam.endpoint),
                      _slider(LiveParam.idle),
                      _slider(LiveParam.phrase),
                    ] else ...[
                      DropdownButtonFormField<String>(
                        initialValue: options.modelId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Local model',
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: LiveOptions.parakeet,
                            child: Text('Parakeet-TDT 0.6B'),
                          ),
                          DropdownMenuItem(
                            value: LiveOptions.qwen,
                            child: Text('Qwen3-ASR 0.6B'),
                          ),
                        ],
                        onChanged: (v) => change(options.copyWith(modelId: v)),
                      ),
                      if (isQwen) ...[
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: options.language,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Language',
                          ),
                          items: [
                            for (final lang in TranscriptionLanguage.all)
                              DropdownMenuItem(
                                value: lang.id,
                                child: Text(lang.label),
                              ),
                          ],
                          onChanged: (v) =>
                              change(options.copyWith(language: v)),
                        ),
                        const SizedBox(height: 12),
                        _slider(LiveParam.tokens),
                      ],
                      const SizedBox(height: 16),
                      const Text(
                        'Shorter windows finish phrases sooner. Longer preview intervals reduce processing.',
                      ),
                      const SizedBox(height: 14),
                      _slider(LiveParam.window),
                      _slider(LiveParam.overlap),
                      _slider(LiveParam.preview),
                      _slider(LiveParam.quiet),
                    ],
                    if (!options.openAI) ...[
                      _slider(LiveParam.threads),
                      _slider(LiveParam.threshold),
                    ],
                    const Text(
                      'Lower the threshold for quiet voices. Raise it if background noise triggers captions.',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              const _AudioSettingsTile(),
              const SizedBox(height: 12),
              _Panel(
                child: Column(
                  children: [
                    _slider(LiveParam.font),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Follow new captions'),
                      value: options.follow,
                      onChanged: (v) => change(options.copyWith(follow: v)),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Keep audio for WAV export'),
                      subtitle: const Text(
                        'Uses about 115 MB per hour. Export after Stop, before the next session.',
                      ),
                      value: options.retainAudio,
                      onChanged: (v) =>
                          change(options.copyWith(retainAudio: v)),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () {
                  resets++;
                  change(
                    LiveOptions(
                      modelId: options.modelId,
                      windowModel: options.windowModel,
                      openAI: options.openAI,
                    ),
                  );
                },
                child: const Text('Reset parameters'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class OpenAIKeyDialog extends StatefulWidget {
  const OpenAIKeyDialog({super.key, required this.keys});
  final RemoteKeyStore keys;
  @override
  State<OpenAIKeyDialog> createState() => _OpenAIKeyDialogState();
}

class _OpenAIKeyDialogState extends State<OpenAIKeyDialog> {
  final _key = TextEditingController();
  final _endpoint = resolveEndpoint(RemotePreset.byId('openai').address);
  bool _busy = true, _saved = false;
  String? _message;
  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    try {
      _saved = await widget.keys.read(_endpoint) != null;
    } catch (_) {
      _message =
          'Could not check secure storage. Unlock your device and try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(bool remove) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (remove) {
        if (!await widget.keys.delete(_endpoint)) {
          throw const RemoteConfigException('Could not remove the key.');
        }
      } else {
        await widget.keys.save(_endpoint, _key.text);
      }
      if (!mounted) return;
      _key.clear();
      _saved = !remove;
      _message = remove ? 'Key removed.' : 'Key saved on this device.';
    } on RemoteConfigException catch (e) {
      _message = e.message;
    } catch (_) {
      _message = 'Could not update secure storage.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('OpenAI API key'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Used for OpenAI Live Transcribe and for Record when you select the OpenAI server. Saving a key keeps your current transcription choices.',
        ),
        const SizedBox(height: 16),
        if (_saved) const Text('A key is saved for api.openai.com.'),
        TextField(
          controller: _key,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          autofillHints: const [],
          enabled: !_busy,
          decoration: InputDecoration(
            labelText: _saved ? 'Replacement key' : 'API key',
          ),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_message!),
          ),
      ],
    ),
    actions: [
      if (_saved)
        TextButton(
          onPressed: _busy ? null : () => _change(true),
          child: const Text('Remove key'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      FilledButton(
        onPressed: _busy ? null : () => _change(false),
        child: Text(_saved ? 'Replace key' : 'Save key'),
      ),
    ],
  );
}
