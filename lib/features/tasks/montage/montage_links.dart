// lib/features/tasks/montage/montage_links.dart
//
// Montage-only "link material" feature: three link groups — Material,
// References, Final — stored as rows in task_attachments (file_type = category,
// file_url = the web link or \\server\share path, file_name = label). Links are
// clickable: a web link opens in the browser; a shared-server path opens the
// file/video in the default app immediately.

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/repositories/task_repository.dart';
import '../../../core/theme/app_theme.dart';

/// (category key, display label) in display order.
const List<(String, String)> kMontageLinkCategories = [
  ('material', 'Material'),
  ('references', 'References'),
  ('final', 'Final'),
];

String montageCategoryLabel(String key) {
  for (final c in kMontageLinkCategories) {
    if (c.$1 == key) return c.$2;
  }
  return key;
}

/// Open a link now: http(s) → browser; anything else (\\server\share\…, a local
/// path, or a file: URI) → open the file/video in the default app.
Future<void> openMontageLink(BuildContext context, String raw) async {
  final url = raw.trim();
  if (url.isEmpty) return;
  try {
    if (url.startsWith('http://') || url.startsWith('https://')) {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      return;
    }
    final path = url.startsWith('file:') ? Uri.parse(url).toFilePath() : url;
    final res = await OpenFilex.open(path);
    if (res.type != ResultType.done) {
      // Fallback: hand the path to the OS as a file URI.
      await launchUrl(Uri.file(path));
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Cannot open link: $e')));
    }
  }
}

/// Folder / file browsing for links: desktop only. A browser cannot reveal a
/// real folder path, and a phone's local path means nothing on other devices.
bool get montageCanBrowseLocal =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux);

/// Default label for a picked path: its last folder/file name.
/// `\\server\share\Clients\Zainab\` → `Zainab`; `D:\Reels\R6.mp4` → `R6.mp4`.
String montagePathLabel(String path) {
  final parts = path
      .split(RegExp(r'[\\/]+'))
      .where((p) => p.trim().isNotEmpty)
      .toList();
  return parts.isEmpty ? path.trim() : parts.last.trim();
}

/// A link the create form will insert after the task exists.
class PendingMontageLink {
  final String category;
  final String url;
  final String? label;
  const PendingMontageLink(this.category, this.url, this.label);
}

/// Dialog to enter one link: category + url (+ optional label). Returns null on
/// cancel.
Future<PendingMontageLink?> showAddMontageLinkDialog(
  BuildContext context, {
  String? fixedCategory,
}) {
  final urlCtrl = TextEditingController();
  final labelCtrl = TextEditingController();
  String category = fixedCategory ?? 'material';
  return showDialog<PendingMontageLink>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        backgroundColor: AppColors.surfaceContainerLowest,
        title: const Text('Add link'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (fixedCategory == null)
                DropdownButtonFormField<String>(
                  initialValue: category,
                  decoration: const InputDecoration(labelText: 'Group'),
                  items: [
                    for (final c in kMontageLinkCategories)
                      DropdownMenuItem(value: c.$1, child: Text(c.$2)),
                  ],
                  onChanged: (v) => setLocal(() => category = v ?? 'material'),
                ),
              TextField(
                controller: urlCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Link or path *',
                  hintText: r'https://…  or  \\server\share\video.mp4',
                ),
              ),
              // Locate: pick a folder or file → its full path is inserted.
              if (montageCanBrowseLocal)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        icon: const Icon(Icons.folder_open_outlined, size: 18),
                        label: const Text('Choose folder'),
                        onPressed: () async {
                          final dir = await getDirectoryPath(
                            confirmButtonText: 'Use this folder',
                          );
                          if (dir == null || dir.isEmpty) return;
                          setLocal(() {
                            urlCtrl.text = dir;
                            if (labelCtrl.text.trim().isEmpty) {
                              labelCtrl.text = montagePathLabel(dir);
                            }
                          });
                        },
                      ),
                      OutlinedButton.icon(
                        icon: const Icon(
                          Icons.insert_drive_file_outlined,
                          size: 18,
                        ),
                        label: const Text('Choose file'),
                        onPressed: () async {
                          final file = await openFile(
                            confirmButtonText: 'Use this file',
                          );
                          if (file == null || file.path.isEmpty) return;
                          setLocal(() {
                            urlCtrl.text = file.path;
                            if (labelCtrl.text.trim().isEmpty) {
                              labelCtrl.text = montagePathLabel(file.path);
                            }
                          });
                        },
                      ),
                    ],
                  ),
                ),
              TextField(
                controller: labelCtrl,
                decoration: const InputDecoration(
                  labelText: 'Label (optional)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final u = urlCtrl.text.trim();
              if (u.isEmpty) return;
              Navigator.of(ctx).pop(
                PendingMontageLink(
                  category,
                  u,
                  labelCtrl.text.trim().isEmpty ? null : labelCtrl.text.trim(),
                ),
              );
            },
            child: const Text('Add'),
          ),
        ],
      ),
    ),
  );
}

/// DB-backed 3-group link section for the task detail sheet. Loads from
/// task_attachments; add/delete hit the database immediately (RLS governs who).
class MontageLinksSection extends StatefulWidget {
  const MontageLinksSection({
    super.key,
    required this.taskId,
    required this.uploadedBy,
    this.canEdit = true,
  });

  final String taskId;
  final String uploadedBy;
  final bool canEdit;

  @override
  State<MontageLinksSection> createState() => _MontageLinksSectionState();
}

class _MontageLinksSectionState extends State<MontageLinksSection> {
  List<Map<String, dynamic>> _links = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await TaskRepository.fetchTaskLinks(widget.taskId);
    if (mounted) {
      setState(() {
        _links = rows;
        _loading = false;
      });
    }
  }

  Future<void> _add(String category) async {
    final link = await showAddMontageLinkDialog(
      context,
      fixedCategory: category,
    );
    if (link == null) return;
    final err = await TaskRepository.addTaskLink(
      taskId: widget.taskId,
      category: link.category,
      url: link.url,
      label: link.label,
      uploadedBy: widget.uploadedBy,
    );
    if (err != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not add link: $err')));
    }
    await _load();
  }

  Future<void> _delete(String id) async {
    await TaskRepository.deleteTaskLink(id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.link, size: 16, color: AppColors.onSurfaceVariant),
              const SizedBox(width: 6),
              Text('Links', style: AppTextStyles.labelMd),
            ],
          ),
          const SizedBox(height: 6),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(8),
              child: SizedBox(
                height: 18,
                width: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            for (final cat in kMontageLinkCategories)
              _categoryBlock(cat.$1, cat.$2),
        ],
      ),
    );
  }

  Widget _categoryBlock(String key, String label) {
    final items = _links.where((l) => l['file_type'] == key).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                label.toUpperCase(),
                style: AppTextStyles.dataSm.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                  color: AppColors.gold,
                ),
              ),
              const Spacer(),
              if (widget.canEdit)
                TextButton.icon(
                  onPressed: () => _add(key),
                  icon: const Icon(Icons.add, size: 14),
                  label: const Text('Add'),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 28),
                  ),
                ),
            ],
          ),
          if (items.isEmpty)
            Text(
              '—',
              style: AppTextStyles.bodySm.copyWith(
                color: AppColors.onSurfaceVariant,
              ),
            )
          else
            for (final l in items)
              InkWell(
                onTap: () => openMontageLink(context, l['file_url'] as String),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.open_in_new,
                        size: 13,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          (l['file_name'] as String?)?.isNotEmpty == true
                              ? l['file_name'] as String
                              : l['file_url'] as String,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySm.copyWith(
                            color: AppColors.primary,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                      if (widget.canEdit)
                        InkWell(
                          onTap: () => _delete(l['id'] as String),
                          child: Icon(
                            Icons.close,
                            size: 14,
                            color: AppColors.onSurfaceVariant,
                          ),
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
