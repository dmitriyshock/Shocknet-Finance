import 'package:flutter/services.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/services/shocknight/ofd_link.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';
import 'import_preview.dart';

enum ReceiptAction { file, photo, scan, text, manual, gmail }

Future<void> receiptMenu(
  BuildContext context,
  AppDB db, {
  required VoidCallback gmail,
  DeviceDocuments files = const DeviceDocuments(),
}) async {
  final action = await sheet<ReceiptAction>(context, (ctx) {
    Widget row(
      IconData icon,
      String name,
      ReceiptAction item, [
      String? hint,
    ]) => SettingRow(icon, name, () => Navigator.pop(ctx, item), detail: hint);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Text(t.sf.import_receipt, style: ctx.heading),
          ),
          row(
            Icons.qr_code_scanner_rounded,
            t.sf.scan_qr,
            ReceiptAction.scan,
            t.sf.scan_help,
          ),
          row(
            Icons.photo_camera_outlined,
            t.sf.photo_receipt,
            ReceiptAction.photo,
          ),
          row(
            Icons.folder_open_rounded,
            t.sf.import_file,
            ReceiptAction.file,
            t.sf.document_help,
          ),
          row(
            Icons.content_paste_rounded,
            t.sf.paste,
            ReceiptAction.text,
            t.sf.paste_help,
          ),
          row(Icons.edit_note_rounded, t.sf.manual_entry, ReceiptAction.manual),
          const Divider(),
          row(
            Icons.mark_email_read_outlined,
            t.sf.gmail_import,
            ReceiptAction.gmail,
          ),
        ],
      ),
    );
  });
  if (action == null || !context.mounted) return;
  try {
    if (action == ReceiptAction.manual) {
      await enterPayment(context, db, receipt: true);
      return;
    }
    if (action == ReceiptAction.gmail) {
      gmail();
      return;
    }
    Future<DocumentInput?> pasteText() =>
        sheet<DocumentInput>(context, (_) => const PasteReceipt());
    final input = switch (action) {
      ReceiptAction.photo || ReceiptAction.scan => await files.photo(),
      ReceiptAction.file => await files.open(),
      ReceiptAction.text => await pasteText(),
      _ => null,
    };
    if (input == null || !context.mounted) return;
    await importReceipt(
      context,
      db,
      input,
      files: files,
      source: switch (action) {
        ReceiptAction.photo => DraftSource.camera,
        ReceiptAction.scan => DraftSource.qr,
        _ => DraftSource.file,
      },
    );
  } on PlatformException catch (e) {
    if (context.mounted) {
      inform(context, e.code == 'limit' ? t.sf.too_large : t.sf.error);
    }
  } catch (e) {
    if (context.mounted) inform(context, reasonFor(e));
  }
}

Future<void> importOfdLink(
  BuildContext context,
  AppDB db,
  List<Uri> links, {
  required DraftSource source,
  String? accountId,
  DateTime? received,
  String? reviewId,
  Future<FinanceDraft> Function(Uri)? reader,
}) async {
  final safe = links.where(OfdLink.supported).take(6).toList();
  if (safe.isEmpty) {
    inform(context, t.sf.ofd_none);
    return;
  }
  final target = safe.length == 1
      ? safe.single
      : await choose<Uri>(context, t.sf.ofd_pick, {
          for (final (i, link) in safe.indexed)
            link: '${t.sf.ofd_number(n: i + 1)} · ${link.host}',
        });
  if (target == null || !context.mounted) return;
  if (!await confirmAction(
        context,
        t.sf.ofd_contact(host: target.host),
        t.sf.ofd_notice,
        action: t.sf.ofd_get,
      ) ||
      !context.mounted) {
    return;
  }
  try {
    final draft = await whileBusy(
      context,
      t.sf.reading,
      () =>
          reader?.call(target) ??
          OfdLink.download(
            target,
            source: source,
            accountId: accountId,
            received: received,
          ),
    );
    if (context.mounted) {
      await enterPayment(context, db, draft: draft, reviewId: reviewId);
    }
  } on Exception {
    if (context.mounted) inform(context, t.sf.ofd_failed);
  }
}

Future<void> importReceipt(
  BuildContext context,
  AppDB db,
  DocumentInput input, {
  DraftSource source = DraftSource.shared,
  DeviceDocuments files = const DeviceDocuments(),
}) async {
  final content = <String>[];
  try {
    final drafts = await whileBusy(
      context,
      t.sf.reading,
      () => files.receipts(
        input,
        source: source,
        qrOnly: source == DraftSource.qr,
        onContent: content.add,
      ),
    );
    if (context.mounted) await previewDrafts(context, db, drafts);
  } on Exception catch (e) {
    if (!context.mounted) return;
    if (e is PlatformException && e.code == 'limit') {
      inform(context, t.sf.too_large);
      return;
    }
    final multiple =
        e is FormatException &&
        const {'multiple_receipts', 'multiple_qr'}.contains(e.message);
    final links = multiple
        ? <Uri>[]
        : content.expand(OfdLink.extract).toSet().toList();
    if (links.isNotEmpty) {
      await importOfdLink(context, db, links, source: source);
      return;
    }
    final manual = await confirmAction(
      context,
      multiple ? t.sf.multiple_receipts : t.sf.unrecognized,
      multiple ? t.sf.separate_receipts : t.sf.unrecognized_tip,
      action: t.sf.manual_entry,
    );
    if (manual && context.mounted) {
      await enterPayment(context, db, receipt: true);
    }
  }
}

class PasteReceipt extends StatefulWidget {
  const PasteReceipt({super.key});
  @override
  State<PasteReceipt> createState() => _PasteReceiptState();
}

class _PasteReceiptState extends State<PasteReceipt> {
  final text = TextEditingController();
  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.sf.paste, style: context.heading),
        const SizedBox(height: 14),
        TextField(
          controller: text,
          autofocus: true,
          keyboardType: TextInputType.multiline,
          autocorrect: false,
          enableSuggestions: false,
          minLines: 4,
          maxLines: 9,
          maxLength: 2000000,
          decoration: fieldDecoration(
            context,
            t.sf.paste_help,
          ).copyWith(counterText: ''),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: text.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, DocumentInput.text(text.text)),
          child: Text(t.sf.read_receipt),
        ),
      ],
    ),
  );
}
