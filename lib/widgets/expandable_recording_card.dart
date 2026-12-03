// lib/widgets/expandable_recording_card.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:audio_waveforms/audio_waveforms.dart';
import 'package:vocal_memo/providers/auth_provider.dart';
import 'package:vocal_memo/widgets/custom_dialog.dart';
import 'package:vocal_memo/widgets/expandable_recording_card/recording_action_bar.dart';
import 'dart:io';
import '../providers/selection_provider.dart';
import '../providers/transcription_provider.dart';
import '../theme/app_theme.dart';
import '../models/recording.dart';
import '../providers/recording_provider.dart';
import '../providers/playback_provider.dart';
import 'expandable_recording_card/recording_card_header.dart';
import 'expandable_recording_card/transcript_preview_box.dart';
import 'expandable_recording_card/transport_controls.dart';
import 'expandable_recording_card/waveform_player_area.dart';
import 'feature_gate_dialog.dart';
import '../services/error_reporter.dart';

class ExpandableRecordingCard extends ConsumerStatefulWidget {
  final Recording recording;

  const ExpandableRecordingCard({super.key, required this.recording});

  @override
  ConsumerState<ExpandableRecordingCard> createState() =>
      _ExpandableRecordingCardState();
}

class _ExpandableRecordingCardState
    extends ConsumerState<ExpandableRecordingCard> {
  bool _isExpanded = false;
  bool _isEditingTitle = false;
  late TextEditingController _titleController;

  // ── Playback state (all driven by PlayerController) ───────────────────────
  PlayerController? _waveformController;
  StreamSubscription<int>? _positionSub;
  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<void>? _completionSub;

  int _currentPositionMs = 0;
  bool _isPlaying = false;
  double _playbackSpeed = 1.0;

  // Backup state
  bool _isBackingUp = false;
  double _backupProgress = 0.0;
  String? _backupError;

  // Download state (for recordings whose audio isn't local yet)
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  String? _downloadError;
  bool _audioAvailableLocally = false;

  // First-expand feature hints
  bool _showCardHints = false;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.recording.title);
    _checkAudioAvailability();
  }

  void _checkAudioAvailability() async {
    final exists = await File(widget.recording.filePath).exists();
    if (mounted) setState(() => _audioAvailableLocally = exists);
  }

  @override
  void didUpdateWidget(covariant ExpandableRecordingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Re-check local file if the recording was updated (e.g. after a download)
    if (oldWidget.recording.filePath != widget.recording.filePath ||
        oldWidget.recording.backupUrl != widget.recording.backupUrl) {
      _checkAudioAvailabilityAndMaybeInitWaveform();
    }
  }

  void _checkAudioAvailabilityAndMaybeInitWaveform() async {
    final exists = await File(widget.recording.filePath).exists();
    if (!mounted) return;
    setState(() => _audioAvailableLocally = exists);
    // If the card is already expanded and we just got audio, load the waveform
    if (_isExpanded && exists && _waveformController == null) {
      _initializeWaveform();
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _cancelSubscriptions();
    _waveformController?.stopPlayer();
    _waveformController?.dispose();
    super.dispose();
  }

  void _cancelSubscriptions() {
    _positionSub?.cancel();
    _playerStateSub?.cancel();
    _completionSub?.cancel();
    _positionSub = null;
    _playerStateSub = null;
    _completionSub = null;
  }

  // ── Expand / collapse ─────────────────────────────────────────────────────

  void _toggleExpanded() {
    setState(() => _isExpanded = !_isExpanded);
    if (_isExpanded) {
      if (_audioAvailableLocally) {
        _initializeWaveform();
      }
    } else {
      _collapseCleanup();
    }
  }

  void _collapseCleanup() {
    _cancelSubscriptions();
    _waveformController?.stopPlayer();
    _waveformController?.dispose();
    _waveformController = null;

    if (ref.read(activeCardPlayerProvider) == widget.recording.id) {
      ref.read(activeCardPlayerProvider.notifier).state = null;
    }

    setState(() {
      _isPlaying = false;
      _currentPositionMs = 0;
      _playbackSpeed = 1.0;
      _isEditingTitle = false;
    });
  }

  // ── Waveform / player initialisation ─────────────────────────────────────

  void _initializeWaveform() async {
    if (!_audioAvailableLocally) return; // No local file — nothing to load
    try {
      _waveformController = PlayerController();

      _waveformController!.updateFrequency = UpdateFrequency.medium;

      _positionSub = _waveformController!.onCurrentDurationChanged.listen((ms) {
        if (mounted) setState(() => _currentPositionMs = ms);
      });

      _playerStateSub = _waveformController!.onPlayerStateChanged.listen((
        state,
      ) {
        if (!mounted) return;
        setState(() => _isPlaying = state == PlayerState.playing);
      });

      _completionSub = _waveformController!.onCompletion.listen((_) async {
        if (!mounted) return;
        setState(() {
          _isPlaying = false;
          _currentPositionMs = 0;
        });
        // ✅ Reset the controller's internal position so startPlayer() works
        //    the next time the user presses play. Without this, the controller
        //    stays at the track end and startPlayer() is a silent no-op.
        await _waveformController?.seekTo(0);
        if (ref.read(activeCardPlayerProvider) == widget.recording.id) {
          ref.read(activeCardPlayerProvider.notifier).state = null;
        }
      });

      final bool hasCachedWaveform =
          widget.recording.waveformData?.isNotEmpty == true;

      await _waveformController!.preparePlayer(
        path: widget.recording.filePath,
        // Only extract if we don't already have it in Hive
        shouldExtractWaveform: !hasCachedWaveform,
        noOfSamplesPerSecond: 10,
      );

      if (_playbackSpeed != 1.0) {
        await _waveformController!.setRate(_playbackSpeed);
      }

      if (mounted) setState(() {});
    } catch (e) {
      if (kDebugMode) print('Error initializing waveform: $e');
    }
  }

  // ── Title editing ─────────────────────────────────────────────────────────

  void _startEditingTitle() {
    if (_isExpanded) {
      setState(() {
        _isEditingTitle = true;
        _titleController.text = widget.recording.title ?? '';
      });
    }
  }

  void _saveTitle() {
    final newTitle = _titleController.text.trim();
    if (newTitle.isNotEmpty && newTitle != widget.recording.title) {
      ref
          .read(recordingProvider.notifier)
          .updateRecording(widget.recording.copyWith(title: newTitle));
    }
    setState(() => _isEditingTitle = false);
  }

  // ── Playback controls ─────────────────────────────────────────────────────

  Future<void> _togglePlayPause() async {
    if (_waveformController == null) return;
    if (_isPlaying) {
      await _waveformController!.pausePlayer();
    } else {
      ref.read(activeCardPlayerProvider.notifier).state = widget.recording.id;
      await _waveformController!.setFinishMode(finishMode: FinishMode.pause).then((_) async {
        await _waveformController!.startPlayer();
      });
    }
  }

  Future<void> _seekTo(int ms) async {
    if (_waveformController == null) return;
    final clamped = ms.clamp(0, widget.recording.duration.inMilliseconds);
    await _waveformController!.seekTo(clamped);
    if (mounted) setState(() => _currentPositionMs = clamped);
  }

  Future<void> _skipForward() async => _seekTo(_currentPositionMs + 10000);
  Future<void> _skipBackward() async => _seekTo(_currentPositionMs - 10000);

  Future<void> _setSpeed(double speed) async {
    if (_waveformController == null) return;
    await _waveformController!.setRate(speed);
    setState(() => _playbackSpeed = speed);
  }

  Future<void> _backupRecording() async {
    if (_isBackingUp) return;

    setState(() {
      _isBackingUp = true;
      _backupProgress = 0.0;
      _backupError = null;
    });

    try {
      final downloadUrl = await ref
          .read(recordingProvider.notifier)
          .backupRecording(
            widget.recording,
            onProgress: (progress) {
              if (mounted) setState(() => _backupProgress = progress);
            },
          );

      if (mounted) {
        if (downloadUrl != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Backup complete ✓'),
              backgroundColor: AppTheme.teal,
              duration: Duration(seconds: 2),
            ),
          );
        } else {
          setState(() => _backupError = 'Backup failed');
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Backup failed. Please try again.'),
              backgroundColor: Colors.red,
              duration: Duration(seconds: 2),
            ),
          );
        }
      }
    } catch (e, st) {
      final message = await ErrorReporter.capture(e, st, reason: 'Backup');
      if (mounted) {
        setState(() => _backupError = message);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isBackingUp = false;
          _backupProgress = 0.0;
        });
      }
    }
  }

  Future<void> _downloadAudio() async {
    if (_isDownloading) return;

    setState(() {
      _isDownloading = true;
      _downloadProgress = 0.0;
      _downloadError = null;
    });

    try {
      final localPath = await ref
          .read(recordingProvider.notifier)
          .downloadAudioLocally(widget.recording);

      if (mounted) {
        if (localPath != null) {
          setState(() => _audioAvailableLocally = true);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Audio downloaded ✓'),
              backgroundColor: AppTheme.teal,
              duration: Duration(seconds: 2),
            ),
          );
          if (_isExpanded && _waveformController == null) {
            _initializeWaveform();
          }
        } else {
          setState(() => _downloadError = 'Download failed');
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Download failed. Please try again.'),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    } catch (e, st) {
      final message = await ErrorReporter.capture(e, st, reason: 'Download');
      if (mounted) {
        setState(() => _downloadError = message);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _downloadProgress = 0.0;
        });
      }
    }
  }

  // ── Share ─────────────────────────────────────────────────────────────────

  Future<void> _shareRecording() async {
    try {
      final file = File(widget.recording.filePath);
      if (await file.exists()) {
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(widget.recording.filePath)],
            text: 'Recording: ${widget.recording.displayTitle}',
          ),
        );
      }
    } catch (e) {
      if (kDebugMode) print('Error sharing: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to share recording')),
        );
      }
    }
  }

  // ── Transcription ─────────────────────────────────────────────────────────

  Future<void> _transcribeRecording() async {
    final canTranscribe = ref.read(canTranscribeProvider);
    if (!canTranscribe) {
      await FeatureGateDialog.show(
        context,
        title: 'Transcription Requires Account',
        message: 'Sign up for free to transcribe recordings with AI.',
        benefits: [
          'AI transcription',
          'Cloud backup & sync',
          'Audio trimming tools',
          'Cross-device access',
        ],
      );
      return;
    }

    final replace = widget.recording.transcript?.isNotEmpty == true;
    if (replace) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Transcribe again?'),
          content: const Text(
              'This replaces the current transcript, including any edits you made.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Replace')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    // Read fresh: the cached provider could still hold yesterday's count.
    final usage = await ref.read(rateLimitServiceProvider).getTodayUsage();
    if (!mounted) return;
    if (!(usage['canTranscribe'] as bool)) {
      final resetTime = ref.read(rateLimitServiceProvider).getTimeUntilReset();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Daily limit reached (10/day). Resets in $resetTime',
              style: TextStyle(
                color: AppTheme.lightGray,
                fontWeight: FontWeight.w600,
              ),
            ),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 4),
          ),
        );
      }
      return;
    }

    try {
      final rateLimitService = ref.read(rateLimitServiceProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                  ),
                ),
                SizedBox(width: 16),
                Text('Transcribing audio…'),
              ],
            ),
            duration: Duration(seconds: 30),
          ),
        );
      }

      await ref
          .read(transcriptionNotifierProvider(widget.recording.id).notifier)
          .transcribe(widget.recording, replace: replace);

      // Counted only once it worked, so failures don't use up the daily limit.
      await rateLimitService.incrementUsage().timeout(
            const Duration(seconds: 10),
            onTimeout: () => false,
          );
      if (mounted) ref.invalidate(dailyUsageProvider);

      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Transcription complete!'),
            backgroundColor: AppTheme.teal,
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e, st) {
      final message = await ErrorReporter.capture(e, st, reason: 'Transcription');
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(activeCardPlayerProvider, (prev, next) {
      if (next != null &&
          next != widget.recording.id &&
          _isPlaying &&
          _waveformController != null) {
        _waveformController!.pausePlayer();
      }
    });

    final transcriptionState = ref.watch(
      transcriptionNotifierProvider(widget.recording.id),
    );

    final selectedIds = ref.watch(selectionProvider);
    final isSelected = selectedIds.contains(widget.recording.id);
    final selectionModeActive = selectedIds.isNotEmpty;

    return GestureDetector(
      onTap: () {
        if (selectionModeActive) {
          ref.read(selectionProvider.notifier).toggle(widget.recording.id);
        } else {
          _toggleExpanded();
        }
      },
      onLongPress: () {
        if (!selectionModeActive) {
          ref.read(selectionProvider.notifier).toggle(widget.recording.id);
          if (_isExpanded) {
            _toggleExpanded();
          }
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? AppTheme.teal
                : (_isExpanded ? AppTheme.teal : AppTheme.mediumGray),
            width: (isSelected || _isExpanded) ? 2 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(
                alpha: (isSelected || _isExpanded) ? 0.1 : 0.05,
              ),
              blurRadius: (isSelected || _isExpanded) ? 8 : 4,
              offset: Offset(0, (isSelected || _isExpanded) ? 4 : 2),
            ),
          ],
        ),
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            RecordingCardHeader(
              recording: widget.recording,
              isExpanded: _isExpanded,
              isEditingTitle: _isEditingTitle,
              titleController: _titleController,
              isTranscribing: transcriptionState.isTranscribing,
              onToggleExpand: _toggleExpanded,
              onStartEditingTitle: _startEditingTitle,
              onSaveTitle: _saveTitle,
              isSelected: isSelected,
              selectionModeActive: selectionModeActive,
            ),

            if (_isExpanded && !selectionModeActive) ...[
              const SizedBox(height: 16),

              if (_audioAvailableLocally)
                WaveformPlayerArea(
                  controller: _waveformController,
                  recording: widget.recording,
                  positionMs: _currentPositionMs,
                  onSeek: _seekTo,
                )
              else
                Container(
                  height: 64,
                  decoration: BoxDecoration(
                    color: AppTheme.mediumGray.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          widget.recording.isBackedUp
                              ? Icons.cloud_download_outlined
                              : Icons.cloud_off_rounded,
                          size: 18,
                          color: Theme.of(
                            context,
                          ).textTheme.displaySmall?.color,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            widget.recording.isBackedUp
                                ? 'Download audio to play'
                                : 'Audio not uploaded yet',
                            style: TextStyle(
                              fontSize: 13,
                              color: Theme.of(
                                context,
                              ).textTheme.displaySmall?.color,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              const SizedBox(height: 8),

              if (_audioAvailableLocally)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatDuration(
                          Duration(milliseconds: _currentPositionMs),
                        ),
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(
                            context,
                          ).textTheme.displaySmall?.color,
                        ),
                      ),
                      if (!_isPlaying)
                        Text(
                          '← drag to seek →',
                          style: TextStyle(
                            fontSize: 10,
                            color: Theme.of(context)
                                .textTheme
                                .displaySmall
                                ?.color
                                ?.withValues(alpha: 0.4),
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      Text(
                        widget.recording.formattedDuration,
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(
                            context,
                          ).textTheme.displaySmall?.color,
                        ),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 16),

              if (_audioAvailableLocally)
                TransportControls(
                  isPlaying: _isPlaying,
                  currentSpeed: _playbackSpeed,
                  onPlayPause: _togglePlayPause,
                  onSkipForward: _skipForward,
                  onSkipBackward: _skipBackward,
                  onSpeedChanged: _setSpeed,
                ),

              const SizedBox(height: 16),

              TranscriptPreviewBox(recording: widget.recording),

              if (widget.recording.transcript != null &&
                  widget.recording.transcript!.isNotEmpty)
                const SizedBox(height: 16),

              if (_showCardHints) ...[
                _CardHintsStrip(
                  onDismiss: () {
                    setState(() => _showCardHints = false);
                  },
                ),
                const SizedBox(height: 8),
              ],

              RecordingActionBar(
                recording: widget.recording,
                isTranscribing: transcriptionState.isTranscribing,
                isBackingUp: _isBackingUp,
                backupProgress: _backupProgress,
                backupError: _backupError,
                isDownloading: _isDownloading,
                downloadProgress: _downloadProgress,
                downloadError: _downloadError,
                audioAvailableLocally: _audioAvailableLocally,
                onTranscribe: _transcribeRecording,
                onBackup: _backupRecording,
                onDownload: _downloadAudio,
                onShare: _shareRecording,
                onDelete: () => _showDeleteConfirmation(context),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showDeleteConfirmation(BuildContext context) {
    CustomDialog.show(
      context,
      icon: Icons.delete_outline_rounded,
      title: 'Delete Recording',
      message: 'Are you sure you want to delete this recording?',
      isDestructive: true,
      content: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.orange.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppTheme.orange, size: 20),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'This action cannot be undone.',
                style: TextStyle(fontSize: 13, color: AppTheme.orange),
              ),
            ),
          ],
        ),
      ),
      confirmText: 'Delete',
      onConfirm: () {
        ref
            .read(recordingProvider.notifier)
            .deleteRecording(widget.recording.id);
      },
    );
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    String twoDigitMinutes = twoDigits(duration.inMinutes.remainder(60));
    String twoDigitSeconds = twoDigits(duration.inSeconds.remainder(60));
    return '$twoDigitMinutes:$twoDigitSeconds';
  }
}

class _CardHintsStrip extends StatelessWidget {
  final VoidCallback onDismiss;

  const _CardHintsStrip({required this.onDismiss});

  static const _hints = [
    _HintItem(
      icon: Icons.content_cut_rounded,
      label: 'Trim',
      color: AppTheme.teal,
    ),
    _HintItem(
      icon: Icons.text_fields_rounded,
      label: 'Transcribe',
      color: AppTheme.teal,
    ),
    _HintItem(
      icon: Icons.cloud_upload_rounded,
      label: 'Backup',
      color: AppTheme.teal,
    ),
    _HintItem(icon: Icons.share_rounded, label: 'Share', color: AppTheme.teal),
    _HintItem(
      icon: Icons.delete_outline_rounded,
      label: 'Delete',
      color: Colors.red,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppTheme.teal.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.teal.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.lightbulb_outline_rounded,
                size: 14,
                color: AppTheme.teal,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'What each button does',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.teal,
                  ),
                ),
              ),
              GestureDetector(
                onTap: onDismiss,
                child: const Icon(Icons.close, size: 14, color: AppTheme.teal),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: _hints
                .map(
                  (h) =>
                      _HintChip(icon: h.icon, label: h.label, color: h.color),
                )
                .toList(),
          ),
        ],
      ),
    );
  }
}

class _HintItem {
  final IconData icon;
  final String label;
  final Color color;
  const _HintItem({
    required this.icon,
    required this.label,
    required this.color,
  });
}

class _HintChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _HintChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(height: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            color: Theme.of(context).textTheme.bodySmall?.color,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
