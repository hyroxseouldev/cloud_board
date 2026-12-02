import 'dart:async';

import 'package:cloud_board/src/app/core/services/firebase_account_scope.dart';
import 'package:firebase_core/firebase_core.dart';

import 'package:cloud_board/src/app/feature/entitlement/presentation/controllers/entitlement_controller.dart';
import 'package:cloud_board/src/app/feature/operations/domain/standby_branding.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/widgets/branding_plan_notice.dart';

import 'package:cloud_board/src/app/core/widgets/hex_color_field.dart';
import 'package:cloud_board/src/app/core/utils/hex_color.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/widgets/store_welcome_board.dart';
import 'package:cloud_board/src/app/core/widgets/app_dropdown_form_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cloud_board/src/app/core/widgets/unsaved_changes_guard.dart';

import 'package:cloud_board/src/app/feature/operations/domain/entities/store_operations.dart';
import 'package:cloud_board/src/app/feature/operations/domain/standby_rotation.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/controllers/store_operations_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_image_source.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/workout_image.dart';

class StandbySettingsScreen extends ConsumerWidget {
  const StandbySettingsScreen({super.key, required this.guard});
  final ExitGuard guard;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = Firebase.apps.isEmpty
        ? null
        : ref.watch(accountOwnerIdProvider).unwrapPrevious();
    final owner = scope?.value;
    if (Firebase.apps.isNotEmpty) {
      final identity = ref.watch(firebaseAccountUserProvider).unwrapPrevious();
      if (identity.isLoading || scope?.isLoading == true) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (identity.value?.isAnonymous != false ||
          identity.value?.uid != owner) {
        return Scaffold(
          appBar: AppBar(title: const Text('대기 화면 설정')),
          body: const Center(child: Text('센터 관리 계정으로 로그인해 주세요.')),
        );
      }
    }
    return ref
        .watch(brandTemplateProvider)
        .unwrapPrevious()
        .when(
          loading: () =>
              const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (e, _) => Scaffold(
            appBar: AppBar(title: const Text('대기 화면 설정')),
            body: Center(child: Text('설정을 불러오지 못했습니다: $e')),
          ),
          data: (brand) => _StandbyEditor(
            key: ValueKey(owner),
            initial: brand,
            guard: guard,
          ),
        );
  }
}

class _StandbyEditor extends HookConsumerWidget {
  const _StandbyEditor({super.key, required this.initial, required this.guard});
  final BrandTemplate initial;
  final ExitGuard guard;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final draft = useState(initial);
    final actions = ref.watch(storeOperationsActionControllerProvider.notifier);
    final plan = ref.watch(planAccessProvider).value;
    final previewNow = useState(DateTime.now());
    useEffect(() {
      final timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => previewNow.value = DateTime.now(),
      );
      return timer.cancel;
    }, const []);
    final keys = useState(
      List.generate(initial.promotionImageUrls.length, (_) => UniqueKey()),
    );
    List<int> legacyMinutes(BrandTemplate brand) => List.generate(
      brand.promotionImageUrls.length,
      (i) => standbyMinutes(brand, i),
    );
    String durationText(BrandTemplate brand) {
      if (brand.promotionDurationSeconds case final value?) return '$value';
      final saved = legacyMinutes(brand).toSet();
      if (saved.isEmpty) return '60';
      return saved.length == 1 ? '${saved.single * 60}' : '';
    }

    final duration = useTextEditingController(text: durationText(initial));
    String? durationError(String? text) {
      if (text?.trim().isEmpty == true && durationText(initial).isEmpty) {
        return null;
      }
      final seconds = int.tryParse(text?.trim() ?? '');
      return seconds != null && seconds >= 1 && seconds <= 86400
          ? null
          : '1~86400초로 입력해 주세요.';
    }

    final dirty = useState(false);
    final busy = useState(false);
    final error = useState<String?>(null);
    final form = useMemoized(() => GlobalKey<FormState>());
    List<bool> flags() => List.generate(
      draft.value.promotionImageUrls.length,
      (i) => standbyImageEnabled(draft.value, i),
    );
    useEffect(() {
      if (!dirty.value && !busy.value && draft.value != initial) {
        draft.value = initial;
        keys.value = List.generate(
          initial.promotionImageUrls.length,
          (_) => UniqueKey(),
        );
        duration.text = durationText(initial);
      }
      return null;
    }, [initial]);
    if (brandingLocked(plan)) {
      return Scaffold(
        appBar: AppBar(title: const Text('대기 화면 설정')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: StoreWelcomeBoard(
                brand: brandPreviewForPlan(initial, plan),
                now: previewNow.value,
              ),
            ),
            const SizedBox(height: 20),
            const BrandingPlanNotice(),
          ],
        ),
      );
    }
    Future<void> add() async {
      try {
        final files = await ImagePicker().pickMultiImage();
        final sources = <String>[];
        for (final file in files) {
          sources.add(
            WorkoutImageSource.fromBytes(
              await file.readAsBytes(),
              contentType: file.mimeType,
            ),
          );
        }
        if (!context.mounted || sources.isEmpty) return;
        draft.value = draft.value.copyWith(
          promotionImageUrls: [...draft.value.promotionImageUrls, ...sources],
          promotionEnabled: [...flags(), ...sources.map((_) => true)],
        );
        keys.value = [...keys.value, ...sources.map((_) => UniqueKey())];
        dirty.value = true;
      } catch (e) {
        if (context.mounted) error.value = '이미지를 불러오지 못했습니다: $e';
      }
    }

    Future<void> save() async {
      if (!form.currentState!.validate()) return;
      final invalidDuration = durationError(duration.text);
      if (invalidDuration != null) {
        error.value = invalidDuration;
        return;
      }
      busy.value = true;
      error.value = null;
      // Only update fields owned by this page, preserving other brand edits.
      final latest = ref.read(brandTemplateProvider).value ?? initial;
      final success = await actions.saveBrandTemplate(
        latest.copyWith(
          storeName: draft.value.storeName,
          standbyMessage: draft.value.standbyMessage,
          standbyFullscreen: draft.value.standbyFullscreen,
          standbyShowText: draft.value.standbyShowText,
          standbyTextColor: draft.value.standbyTextColor,
          standbyBackgroundColor: draft.value.standbyBackgroundColor,
          standbyTextPosition: draft.value.standbyTextPosition,
          promotionImageUrls: draft.value.promotionImageUrls,
          promotionEnabled: draft.value.promotionEnabled,
          promotionDurationSeconds: draft.value.promotionDurationSeconds,
          promotionDurationMinutes: draft.value.promotionDurationMinutes,
          standbyTransition: draft.value.standbyTransition,
          standbyImageFit: draft.value.standbyImageFit,
        ),
      );
      if (!context.mounted) return;
      busy.value = false;
      if (!success) {
        error.value = '저장하지 못했습니다. 변경사항은 유지됩니다. 연결을 확인하고 다시 저장해 주세요.';
        return;
      }
      dirty.value = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go('/operations');
          }
        }
      });
    }

    return UnsavedChangesGuard(
      guard: guard,
      dirty: dirty.value,
      blocked: busy.value,
      child: Scaffold(
        appBar: AppBar(title: const Text('대기 화면 설정')),
        body: AbsorbPointer(
          absorbing: busy.value,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Form(
                key: form,
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    const Text(
                      '켠 이미지를 등록 순서대로 재생합니다. 표시할 이미지가 없으면 기본 대기 화면을 표시합니다.',
                    ),
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: StoreWelcomeBoard(
                          brand: draft.value,
                          now: previewNow.value,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    SwitchListTile(
                      title: const Text('이미지를 전체 배경으로'),
                      value: draft.value.standbyFullscreen,
                      onChanged: (v) {
                        draft.value = draft.value.copyWith(
                          standbyFullscreen: v,
                        );
                        dirty.value = true;
                      },
                    ),
                    SwitchListTile(
                      title: const Text('대기 문구 표시'),
                      value: draft.value.standbyShowText,
                      onChanged: (v) {
                        draft.value = draft.value.copyWith(standbyShowText: v);
                        dirty.value = true;
                      },
                    ),
                    TextFormField(
                      initialValue: draft.value.storeName,
                      maxLength: 60,
                      decoration: const InputDecoration(labelText: '매장 이름'),
                      onChanged: (v) {
                        draft.value = draft.value.copyWith(storeName: v);
                        dirty.value = true;
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      initialValue: draft.value.standbyMessage,
                      maxLength: 200,
                      maxLines: 3,
                      decoration: const InputDecoration(labelText: '대기 문구'),
                      onChanged: (v) {
                        draft.value = draft.value.copyWith(standbyMessage: v);
                        dirty.value = true;
                      },
                    ),
                    const SizedBox(height: 12),
                    AppDropdownFormField<String>(
                      initialValue: draft.value.standbyTextPosition,
                      decoration: const InputDecoration(labelText: '문구 위치'),
                      items: const [
                        DropdownMenuItem(value: 'topLeft', child: Text('왼쪽 위')),
                        DropdownMenuItem(value: 'center', child: Text('가운데')),
                        DropdownMenuItem(
                          value: 'bottomLeft',
                          child: Text('왼쪽 아래'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          draft.value = draft.value.copyWith(
                            standbyTextPosition: v,
                          );
                          dirty.value = true;
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    HexColorField(
                      label: '대기 문구 색상',
                      initialValue:
                          '#${draft.value.standbyTextColor.toRadixString(16).padLeft(8, '0').substring(2)}',
                      onChanged: (v) {
                        final color = parseHexColor(v);
                        if (color == null) return;
                        draft.value = draft.value.copyWith(
                          standbyTextColor: color,
                        );
                        dirty.value = true;
                      },
                    ),
                    const SizedBox(height: 12),
                    HexColorField(
                      label: '배경색',
                      initialValue:
                          '#${draft.value.standbyBackgroundColor.toRadixString(16).padLeft(8, '0').substring(2)}',
                      onChanged: (v) {
                        final color = parseHexColor(v);
                        if (color == null) return;
                        draft.value = draft.value.copyWith(
                          standbyBackgroundColor: color,
                        );
                        dirty.value = true;
                      },
                    ),
                    const SizedBox(height: 20),
                    AppDropdownFormField<StandbyImageFit>(
                      initialValue: draft.value.standbyImageFit,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '이미지 표시 방식'),
                      items: const [
                        DropdownMenuItem(
                          value: StandbyImageFit.contain,
                          child: Text('전체 보기 (이미지 전체 표시)'),
                        ),
                        DropdownMenuItem(
                          value: StandbyImageFit.cover,
                          child: Text('화면 꽉 채우기 (일부 잘릴 수 있음)'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          draft.value = draft.value.copyWith(
                            standbyImageFit: v,
                          );
                          dirty.value = true;
                        }
                      },
                    ),
                    const SizedBox(height: 20),
                    AppDropdownFormField<StandbyTransition>(
                      initialValue: draft.value.standbyTransition,
                      decoration: const InputDecoration(labelText: '전환 효과'),
                      items: const [
                        DropdownMenuItem(
                          value: StandbyTransition.none,
                          child: Text('없음'),
                        ),
                        DropdownMenuItem(
                          value: StandbyTransition.fade,
                          child: Text('페이드'),
                        ),
                        DropdownMenuItem(
                          value: StandbyTransition.slide,
                          child: Text('슬라이드'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          draft.value = draft.value.copyWith(
                            standbyTransition: v,
                          );
                          dirty.value = true;
                        }
                      },
                    ),
                    const SizedBox(height: 20),
                    TextFormField(
                      controller: duration,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: '이미지 공통 표시 시간 (초)',
                        suffixText: '초',
                        helperText: durationText(initial).isEmpty
                            ? '공통 시간을 입력할 때까지 기존 이미지별 시간을 사용합니다.'
                            : null,
                      ),
                      validator: durationError,
                      onChanged: (v) {
                        if (durationError(v) == null) {
                          draft.value = draft.value.copyWith(
                            promotionDurationSeconds: int.tryParse(v.trim()),
                          );
                        }
                        dirty.value = true;
                      },
                    ),
                    const SizedBox(height: 20),
                    ReorderableListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      buildDefaultDragHandles: false,
                      itemCount: keys.value.length,
                      onReorderItem: (oldIndex, newIndex) {
                        final images = [...draft.value.promotionImageUrls];
                        final enabled = flags();
                        enabled.insert(newIndex, enabled.removeAt(oldIndex));
                        final times = legacyMinutes(draft.value);
                        final ids = [...keys.value];
                        images.insert(newIndex, images.removeAt(oldIndex));
                        times.insert(newIndex, times.removeAt(oldIndex));
                        ids.insert(newIndex, ids.removeAt(oldIndex));
                        draft.value = draft.value.copyWith(
                          promotionImageUrls: images,
                          promotionEnabled: enabled,
                          promotionDurationMinutes: times,
                        );
                        keys.value = ids;
                        dirty.value = true;
                      },
                      itemBuilder: (context, i) => Card(
                        key: keys.value[i],
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  ReorderableDragStartListener(
                                    index: i,
                                    child: const Padding(
                                      padding: EdgeInsets.all(12),
                                      child: Icon(Icons.drag_handle),
                                    ),
                                  ),
                                  Expanded(child: Text('이미지 ${i + 1}')),
                                  Semantics(
                                    label: '이미지 ${i + 1} 사용',
                                    child: Switch(
                                      key: ValueKey('standby-enabled-$i'),
                                      value: standbyImageEnabled(
                                        draft.value,
                                        i,
                                      ),
                                      onChanged: (flag) {
                                        final enabled = flags();
                                        enabled[i] = flag;
                                        draft.value = draft.value.copyWith(
                                          promotionEnabled: enabled,
                                        );
                                        dirty.value = true;
                                      },
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '이미지 삭제',
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () {
                                      final images = [
                                        ...draft.value.promotionImageUrls,
                                      ]..removeAt(i);
                                      draft.value = draft.value.copyWith(
                                        promotionImageUrls: images,
                                        promotionEnabled: flags()..removeAt(i),
                                        promotionDurationMinutes: legacyMinutes(
                                          draft.value,
                                        )..removeAt(i),
                                      );
                                      keys.value = [...keys.value]..removeAt(i);
                                      dirty.value = true;
                                    },
                                  ),
                                ],
                              ),
                              SizedBox(
                                height: 150,
                                width: double.infinity,
                                child: WorkoutImage(
                                  source: draft.value.promotionImageUrls[i],
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: busy.value ? null : add,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      label: const Text('이미지 추가'),
                    ),
                    if (error.value != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          error.value!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: busy.value ? null : save,
                      icon: busy.value
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save_outlined),
                      label: Text(
                        busy.value
                            ? '저장 중…'
                            : error.value == null
                            ? '저장'
                            : '다시 저장',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
