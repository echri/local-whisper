part of 'app.dart';

class _AudioSettingsTile extends StatelessWidget {
  const _AudioSettingsTile();

  @override
  Widget build(BuildContext context) => _Panel(
    child: ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Audio processing'),
      subtitle: const Text('Noise reduction and volume for Record and Live'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        final profile = await AudioProcessing.load();
        if (context.mounted) {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => AudioSettingsPage(initial: profile),
            ),
          );
        }
      },
    ),
  );
}

class AudioSettingsPage extends StatefulWidget {
  const AudioSettingsPage({super.key, required this.initial});
  final AudioProcessing initial;

  @override
  State<AudioSettingsPage> createState() => _AudioSettingsPageState();
}

class _AudioSettingsPageState extends State<AudioSettingsPage> {
  late AudioProcessing profile = widget.initial;
  bool saving = false;
  void change(AudioProcessing next) => setState(() => profile = next);

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      if (await profile.save()) {
        if (mounted) Navigator.pop(context);
        return;
      }
    } on Exception {
      // Keep the unsaved draft available to retry.
    }
    if (!mounted) return;
    setState(() => saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not save audio settings.')),
    );
  }

  Widget _gain(GainParam p) {
    final value = profile[p];
    final max = p == GainParam.initialGain
        ? math.min(p.max, profile[GainParam.maxGain])
        : p.max;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(p.label)),
            Text(
              '$value ${p.unit}',
              style: const TextStyle(color: AppPalette.accent),
            ),
          ],
        ),
        Slider(
          min: p.min.toDouble(),
          max: max.toDouble(),
          divisions: max - p.min,
          value: value.toDouble(),
          label: '$value ${p.unit}',
          semanticFormatterCallback: (v) => '${p.label} ${v.round()} ${p.unit}',
          onChanged: (v) =>
              change(profile.customize(parameter: p, value: v.round())),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Audio processing'),
      actions: [
        TextButton(onPressed: saving ? null : _save, child: const Text('Save')),
      ],
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Applies on this device before transcription or upload. Changes start with the next recording or Live session.',
          ),
          const SizedBox(height: 16),
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<AudioPreset>(
                  key: ValueKey(profile.preset),
                  decoration: const InputDecoration(labelText: 'Preset'),
                  initialValue: profile.preset,
                  isExpanded: true,
                  items: [
                    for (final p in AudioPreset.values)
                      DropdownMenuItem(value: p, child: Text(p.label)),
                  ],
                  onChanged: (p) {
                    if (p != null) change(profile.select(p));
                  },
                ),
                const SizedBox(height: 12),
                Text(switch (profile.preset) {
                  AudioPreset.original =>
                    'Bypass all app audio processing. Live still uses its volume threshold.',
                  AudioPreset.quiet =>
                    'Light noise reduction and a smaller volume boost.',
                  AudioPreset.balanced =>
                    'Moderate noise reduction for everyday speech and steady fan noise.',
                  AudioPreset.noisy =>
                    'Stronger suppression for an air conditioner or a loud room. Quiet words may soften.',
                  AudioPreset.distant =>
                    'More gain for a distant voice. Room noise can also get louder.',
                  AudioPreset.custom =>
                    'Your own combination of filters and gain.',
                }),
              ],
            ),
          ),
          if (profile.enabled) ...[
            const SizedBox(height: 12),
            _Panel(
              child: Column(
                children: [
                  DropdownButtonFormField<int>(
                    key: ValueKey(profile.suppression),
                    initialValue: profile.suppression,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Noise suppression',
                    ),
                    items: [
                      for (final (i, label)
                          in AudioProcessing.strengths.indexed)
                        DropdownMenuItem(value: i, child: Text(label)),
                    ],
                    onChanged: (v) {
                      if (v != null) change(profile.customize(suppression: v));
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('High-pass filter'),
                    subtitle: const Text('Reduce low rumble below 80 Hz.'),
                    value: profile.highPass,
                    onChanged: (v) => change(profile.customize(highPass: v)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Speech detection'),
                    subtitle: const Text(
                      'Help Live ignore background noise. Record waits for confirmation if it hears no speech.',
                    ),
                    value: profile.vad,
                    onChanged: (v) => change(profile.customize(vad: v)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _Panel(
              child: Column(
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Automatic gain'),
                    subtitle: const Text(
                      'Adjust volume as you speak. A limiter protects against loud peaks in both modes.',
                    ),
                    value: profile.automatic,
                    onChanged: (v) => change(profile.customize(automatic: v)),
                  ),
                  if (profile.automatic)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Gain limits and speed'),
                      children: [
                        for (final p in GainParam.values)
                          if (p != GainParam.manualGain) _gain(p),
                      ],
                    )
                  else
                    _gain(GainParam.manualGain),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          _Panel(
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Export original Live audio'),
              subtitle: const Text(
                'When WAV export is enabled in Live, save the microphone input instead of the processed audio.',
              ),
              value: profile.originalWav,
              onChanged: (v) => change(profile.customize(originalWav: v)),
            ),
          ),
          TextButton(
            onPressed: () => change(const AudioProcessing()),
            child: const Text('Restore defaults'),
          ),
        ],
      ),
    ),
  );
}

class _AudioMonitor extends StatefulWidget {
  const _AudioMonitor(this.meter);
  final AudioMeter meter;
  @override
  State<_AudioMonitor> createState() => _AudioMonitorState();
}

class _AudioMonitorState extends State<_AudioMonitor> {
  bool expanded = false;

  Widget _bar(String label, double level) => Row(
    children: [
      SizedBox(width: 62, child: Text(label)),
      Expanded(
        child: LinearProgressIndicator(value: ((level + 72) / 72).clamp(0, 1)),
      ),
      SizedBox(
        width: 92,
        child: Text('${level.round()} dBFS', textAlign: TextAlign.end),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final m = widget.meter;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        children: [
          TextButton.icon(
            onPressed: () => setState(() => expanded = !expanded),
            icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
            label: const Text('Audio levels'),
          ),
          if (expanded)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .16,
              ),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    _bar('Input', m.input),
                    _bar('Output', m.output),
                    Wrap(
                      spacing: 12,
                      children: [
                        Text('Gain ${m.gain.toStringAsFixed(1)} dB'),
                        if (m.noise != null)
                          Text('Noise ≈ ${m.noise!.round()} dBFS'),
                        if (m.speech != null)
                          Text(m.speech! ? 'Speech' : 'No speech'),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
