// lib/providers/audio_studio_provider.dart
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/audio_effects.dart';
import '../services/audio_studio_service.dart';

final audioStudioServiceProvider =
    Provider<AudioStudioService>((ref) => AudioStudioService());

/// The user's own effect presets by name, kept on this device.
final savedPresetsProvider =
    StateNotifierProvider<SavedPresetsNotifier, Map<String, AudioEffects>>(
        (ref) => SavedPresetsNotifier()..load());

class SavedPresetsNotifier extends StateNotifier<Map<String, AudioEffects>> {
  SavedPresetsNotifier() : super(const {});

  static Future<Box<String>> get _box => Hive.openBox<String>('audio_presets');

  Future<void> load() async {
    final box = await _box;
    if (!mounted) return;
    state = {
      for (final name in box.keys.cast<String>())
        name: AudioEffects.fromJson(
            jsonDecode(box.get(name)!) as Map<String, dynamic>),
    };
  }

  Future<void> save(String name, AudioEffects effects) async {
    await (await _box).put(name, jsonEncode(effects.toJson()));
    if (mounted) state = {...state, name: effects};
  }

  Future<void> remove(String name) async {
    await (await _box).delete(name);
    if (mounted) state = {...state}..remove(name);
  }
}
